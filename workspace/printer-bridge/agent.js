'use strict';
// Outbound-only print agent. It makes HTTPS calls to the cloud (Supabase PostgREST) and never
// listens on the network. It claims pending print jobs for its site, sends ESC/POS to the local
// printer on TCP 9100, and reports the result. Failed sends are retried, then marked failed.

const net = require('net');
const fs = require('fs');
const path = require('path');
const escpos = require('./escpos');

const CFG_PATH = process.env.TV_AGENT_CONFIG || path.join(__dirname, 'agent.config.json');
const cfg = JSON.parse(fs.readFileSync(CFG_PATH, 'utf8'));
const CLOUD = (cfg.cloudUrl || '').replace(/\/$/, '');
const KEY = process.env.TV_AGENT_KEY || cfg.agentKey || '';
const SITE = cfg.siteId;
const AGENT_ID = cfg.agentId || 'agent-' + SITE;
const POLL_MS = cfg.pollMs || 2000;
const HEARTBEAT_MS = cfg.heartbeatMs || 30000;
const printers = new Map((cfg.printers || []).map((p) => [p.id, p]));

function headers(extra = {}) {
  return { apikey: KEY, Authorization: 'Bearer ' + KEY, 'Content-Type': 'application/json', ...extra };
}

async function rest(method, pathAndQuery, body, prefer) {
  const res = await fetch(CLOUD + '/rest/v1/' + pathAndQuery, {
    method,
    headers: headers(prefer ? { Prefer: prefer } : {}),
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  if (!res.ok) throw new Error(`${method} ${pathAndQuery} -> HTTP ${res.status}`);
  const text = await res.text();
  return text ? JSON.parse(text) : null;
}

function sendRaw(printer, data, timeout = 4000) {
  return new Promise((resolve, reject) => {
    const sock = net.connect({ host: printer.ip, port: printer.port || 9100 });
    let settled = false;
    const finish = (err) => { if (settled) return; settled = true; sock.destroy(); err ? reject(err) : resolve(); };
    sock.setTimeout(timeout, () => finish(new Error('printer did not respond in time')));
    sock.on('error', finish);
    sock.on('connect', () => sock.end(data, () => finish(null)));
  });
}

function buildBuffer(job, printer) {
  if (job.kind === 'test') return escpos.buildTest(printer.name, printer.paper);
  if (job.kind === 'check') return escpos.buildCheck(job.payload, printer.paper, { kick: printer.drawer });
  throw new Error('unknown job kind: ' + job.kind);
}

async function printWithRetry(job, printer) {
  const data = buildBuffer(job, printer);
  let lastErr = null;
  for (let attempt = 1; attempt <= 3; attempt++) {
    try { await sendRaw(printer, data); return { attempts: attempt }; }
    catch (err) { lastErr = err; if (attempt < 3) await new Promise((r) => setTimeout(r, 400 * attempt)); }
  }
  throw Object.assign(lastErr, { attempts: 3 });
}

async function claimNext() {
  const pending = await rest('GET',
    `print_jobs?site_id=eq.${encodeURIComponent(SITE)}&status=eq.pending&order=created_at.asc&limit=5`);
  for (const job of pending || []) {
    // Atomic claim: only one agent can move the row from pending to claimed.
    const won = await rest('PATCH',
      `print_jobs?id=eq.${encodeURIComponent(job.id)}&status=eq.pending`,
      { status: 'claimed', claimed_by: AGENT_ID, claimed_at: new Date().toISOString() },
      'return=representation');
    if (won && won.length) return won[0];
  }
  return null;
}

async function processOne() {
  const job = await claimNext();
  if (!job) return false;
  const printer = printers.get(job.printer_id);
  const patch = async (fields) => rest('PATCH', `print_jobs?id=eq.${encodeURIComponent(job.id)}`, fields);
  if (!printer) { await patch({ status: 'failed', error: 'printer not configured on this site', finished_at: new Date().toISOString() }); return true; }
  try {
    const { attempts } = await printWithRetry(job, printer);
    await patch({ status: 'done', attempts, error: null, finished_at: new Date().toISOString() });
  } catch (err) {
    await patch({ status: 'failed', attempts: err.attempts || 3, error: err.message, finished_at: new Date().toISOString() });
  }
  return true;
}

async function heartbeat() {
  const status = {};
  for (const p of printers.values()) {
    try { await sendRaw(p, Buffer.from([0x10, 0x04, 0x01]), 2000); status[p.id] = 'reachable'; }
    catch { status[p.id] = 'unreachable'; }
  }
  await rest('POST', 'agent_heartbeats?on_conflict=agent_id', { agent_id: AGENT_ID, site_id: SITE, seen_at: new Date().toISOString(), printers: status }, 'resolution=merge-duplicates');
}

async function loop() {
  let lastBeat = 0;
  for (;;) {
    try {
      if (Date.now() - lastBeat > HEARTBEAT_MS) { await heartbeat(); lastBeat = Date.now(); }
      const worked = await processOne();
      if (worked) continue;
    } catch (err) {
      console.error(new Date().toISOString(), 'agent error:', err.message);
    }
    await new Promise((r) => setTimeout(r, POLL_MS));
  }
}

if (require.main === module) loop();
module.exports = { processOne, heartbeat, claimNext };
