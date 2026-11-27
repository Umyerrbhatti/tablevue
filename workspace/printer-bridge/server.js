'use strict';
// TableVue print bridge: serves the host app on the restaurant LAN and sends
// ESC/POS receipts to Epson thermal printers over raw TCP (port 9100).

const http = require('http');
const fs = require('fs');
const path = require('path');
const net = require('net');
const crypto = require('crypto');
const escpos = require('./escpos');

const CFG_PATH = process.env.TV_PRINT_CONFIG || path.join(__dirname, 'config.json');
const cfg = JSON.parse(fs.readFileSync(CFG_PATH, 'utf8'));
const TOKEN = process.env.TV_PRINT_TOKEN || cfg.token || '';
if (TOKEN.length < 16) {
  console.error('Set a bridge token of at least 16 characters (TV_PRINT_TOKEN env var or "token" in config).');
  process.exit(1);
}
const STATIC_DIR = path.resolve(__dirname, cfg.staticDir || 'public');
const MAX_BODY = 64 * 1024;
const jobs = new Map();
const queues = new Map();

function isAllowedIPv4(ip, allowLoopback) {
  const p = String(ip).split('.').map(Number);
  if (p.length !== 4 || p.some((n) => !Number.isInteger(n) || n < 0 || n > 255)) return false;
  if (allowLoopback && p[0] === 127) return true;
  return p[0] === 10 || (p[0] === 172 && p[1] >= 16 && p[1] <= 31) || (p[0] === 192 && p[1] === 168);
}

function validatePrinter(input, existingId) {
  const errors = [];
  const name = String(input.name || '').trim();
  const ip = String(input.ip || '').trim();
  const port = Number(input.port || 9100);
  const paper = Number(input.paper || 80);
  const id = existingId || String(input.id || name).trim().toLowerCase().replace(/[^a-z0-9-]+/g, '-').replace(/^-|-$/g, '');
  if (!name || name.length > 40) errors.push('Name is required (max 40 characters).');
  if (!isAllowedIPv4(ip, cfg.allowLoopback)) errors.push('IP must be a private LAN address, e.g. 192.168.10.50.');
  if (!Number.isInteger(port) || port < 1 || port > 65535) errors.push('Port must be between 1 and 65535 (Epson default is 9100).');
  if (paper !== 58 && paper !== 80) errors.push('Paper width must be 58 or 80 mm.');
  if (!existingId && !id) errors.push('Printer needs a name that produces a valid id.');
  if (!existingId && (cfg.printers || []).some((p) => p.id === id)) errors.push('A printer with this name already exists.');
  if (!existingId && (cfg.printers || []).some((p) => p.ip === ip && p.port === port)) errors.push('This IP and port are already registered.');
  return { errors, printer: { id, name, ip, port, paper, cut: input.cut !== false, drawer: !!input.drawer } };
}

function saveConfig() {
  const tmp = CFG_PATH + '.tmp';
  fs.writeFileSync(tmp, JSON.stringify(cfg, null, 2));
  fs.renameSync(tmp, CFG_PATH);
}

function sendRaw(printer, data, { wantReply = false, timeout = 4000 } = {}) {
  return new Promise((resolve, reject) => {
    const sock = net.connect({ host: printer.ip, port: printer.port || 9100 });
    let reply = Buffer.alloc(0);
    let settled = false;
    const finish = (err, value) => {
      if (settled) return;
      settled = true;
      sock.destroy();
      err ? reject(err) : resolve(value);
    };
    sock.setTimeout(timeout, () => finish(new Error('printer did not respond in time')));
    sock.on('error', (err) => finish(err));
    sock.on('connect', () => {
      if (wantReply) {
        sock.on('data', (chunk) => { reply = Buffer.concat([reply, chunk]); if (reply.length) finish(null, reply[0]); });
        sock.write(data);
      } else {
        sock.end(data, () => finish(null, null));
      }
    });
  });
}

async function printerStatus(printer) {
  try {
    const online = escpos.parseOnline(await sendRaw(printer, escpos.STATUS_ONLINE, { wantReply: true }));
    if (!online) return { online: false, paperLow: false, paperOut: false };
    const paper = escpos.parsePaper(await sendRaw(printer, escpos.STATUS_PAPER, { wantReply: true }));
    return { online: true, ...paper };
  } catch (err) {
    return { online: false, error: err.message };
  }
}

function enqueue(printerId, makeBuffer, kind) {
  const printer = (cfg.printers || []).find((p) => p.id === printerId);
  if (!printer) return null;
  const job = { id: crypto.randomUUID(), printerId, kind, status: 'queued', attempts: 0, error: null, createdAt: new Date().toISOString(), finishedAt: null };
  jobs.set(job.id, job);
  if (jobs.size > 200) jobs.delete(jobs.keys().next().value);
  const prev = queues.get(printerId) || Promise.resolve();
  const next = prev.then(() => runJob(job, printer, makeBuffer));
  queues.set(printerId, next.catch(() => {}));
  return job;
}

async function runJob(job, printer, makeBuffer) {
  job.status = 'printing';
  const data = makeBuffer();
  for (let attempt = 1; attempt <= 3; attempt++) {
    job.attempts = attempt;
    try {
      await sendRaw(printer, data);
      job.status = 'done';
      job.error = null;
      job.finishedAt = new Date().toISOString();
      return;
    } catch (err) {
      job.error = err.message;
      if (attempt < 3) await new Promise((r) => setTimeout(r, 400 * attempt));
    }
  }
  job.status = 'failed';
  job.finishedAt = new Date().toISOString();
}

function send(res, code, body) {
  const data = JSON.stringify(body);
  res.writeHead(code, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store' });
  res.end(data);
}

function authorised(req) {
  const header = req.headers.authorization || '';
  const given = Buffer.from(header.replace(/^Bearer\s+/i, ''));
  const expected = Buffer.from(TOKEN);
  return given.length === expected.length && crypto.timingSafeEqual(given, expected);
}

function readBody(req) {
  return new Promise((resolve, reject) => {
    let size = 0;
    const chunks = [];
    req.on('data', (c) => {
      size += c.length;
      if (size > MAX_BODY) { reject(new Error('body too large')); req.destroy(); return; }
      chunks.push(c);
    });
    req.on('end', () => {
      try { resolve(chunks.length ? JSON.parse(Buffer.concat(chunks).toString('utf8')) : {}); }
      catch { reject(new Error('invalid JSON')); }
    });
    req.on('error', reject);
  });
}

function serveStatic(req, res, urlPath) {
  const rel = urlPath === '/' ? 'host.html' : decodeURIComponent(urlPath.slice(1));
  const file = path.resolve(STATIC_DIR, rel);
  if (!file.startsWith(STATIC_DIR + path.sep)) return send(res, 403, { error: 'forbidden' });
  fs.readFile(file, (err, data) => {
    if (err) return send(res, 404, { error: 'not found' });
    const type = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css', '.png': 'image/png' }[path.extname(file)] || 'application/octet-stream';
    res.writeHead(200, { 'Content-Type': type, 'Cache-Control': 'no-cache' });
    res.end(data);
  });
}

async function handleApi(req, res, url) {
  const parts = url.pathname.split('/').filter(Boolean); // ['api', ...]
  const method = req.method;

  if (method === 'GET' && url.pathname === '/api/health') {
    return send(res, 200, { ok: true, printers: (cfg.printers || []).length, time: new Date().toISOString() });
  }
  if (!authorised(req)) return send(res, 401, { error: 'bad or missing token' });

  if (method === 'GET' && url.pathname === '/api/printers') {
    return send(res, 200, { printers: cfg.printers || [] });
  }
  if (method === 'POST' && url.pathname === '/api/printers') {
    const body = await readBody(req);
    const { errors, printer } = validatePrinter(body);
    if (errors.length) return send(res, 422, { error: errors.join(' ') });
    cfg.printers = [...(cfg.printers || []), printer];
    saveConfig();
    return send(res, 201, { printer });
  }
  if (parts.length === 3 && method === 'DELETE') {
    const before = (cfg.printers || []).length;
    cfg.printers = (cfg.printers || []).filter((p) => p.id !== parts[2]);
    if (cfg.printers.length === before) return send(res, 404, { error: 'printer not found' });
    saveConfig();
    return send(res, 200, { removed: parts[2] });
  }
  if (parts.length === 4 && parts[1] === 'printers') {
    const printer = (cfg.printers || []).find((p) => p.id === parts[2]);
    if (!printer) return send(res, 404, { error: 'printer not found' });
    const action = parts[3];
    if (method === 'GET' && action === 'status') return send(res, 200, await printerStatus(printer));
    if (method === 'POST' && action === 'test') {
      const job = enqueue(printer.id, () => escpos.buildTest(printer.name, printer.paper), 'test');
      return send(res, 202, { id: job.id, status: job.status });
    }
    if (method === 'POST' && action === 'check') {
      const check = await readBody(req);
      const clean = {
        restaurant: String(check.restaurant || '').slice(0, 40),
        date: String(check.date || '').slice(0, 30),
        time: String(check.time || '').slice(0, 30),
        guest: String(check.guest || '').slice(0, 60),
        party: Number(check.party) || 0,
        table: String(check.table || '').slice(0, 20),
        server: String(check.server || '').slice(0, 30),
        total: check.total == null ? null : Number(check.total),
        deposit: Number(check.deposit) || 0,
        managerComment: String(check.managerComment || '').slice(0, 300),
        items: Array.isArray(check.items) ? check.items.slice(0, 60) : [],
      };
      const job = enqueue(printer.id, () => escpos.buildCheck(clean, printer.paper, { kick: printer.drawer }), 'check');
      return send(res, 202, { id: job.id, status: job.status });
    }
  }
  if (method === 'GET' && parts.length === 3 && parts[1] === 'jobs') {
    const job = jobs.get(parts[2]);
    return job ? send(res, 200, job) : send(res, 404, { error: 'job not found' });
  }
  if (method === 'GET' && url.pathname === '/api/jobs') {
    return send(res, 200, { jobs: [...jobs.values()].slice(-50).reverse() });
  }
  return send(res, 404, { error: 'no such route' });
}

const server = http.createServer((req, res) => {
  const url = new URL(req.url, 'http://bridge');
  const run = url.pathname.startsWith('/api/') || url.pathname === '/api'
    ? handleApi(req, res, url)
    : Promise.resolve(serveStatic(req, res, url.pathname));
  run.catch((err) => {
    const code = err.message === 'body too large' ? 413 : err.message === 'invalid JSON' ? 400 : 500;
    if (!res.headersSent) send(res, code, { error: code === 500 ? 'internal error' : err.message });
  });
});

const port = Number(process.env.PORT || cfg.port || 8080);
const host = cfg.host || '0.0.0.0';
server.listen(port, host, () => console.log(`TableVue print bridge on http://${host}:${port}  printers=${(cfg.printers || []).length}`));

module.exports = { server, isAllowedIPv4, validatePrinter };
