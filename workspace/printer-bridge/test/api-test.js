'use strict';
const { spawn } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');
const assert = require('assert');
const { startFakeEpson } = require('./fake-epson');
const escpos = require('../escpos');

const TOKEN = 'test-token-1234567890';
const BRIDGE = 'http://127.0.0.1:8099';
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'tv-bridge-'));
const cfgPath = path.join(dir, 'config.json');
fs.writeFileSync(cfgPath, JSON.stringify({ port: 8099, host: '127.0.0.1', staticDir: path.join(__dirname, '..', 'public'), allowLoopback: true, printers: [
  { id: 'check-desk', name: 'Test Epson', ip: '127.0.0.1', port: 9190, paper: 80, cut: true, drawer: false },
] }));

const waitBytes = async (epson, text) => {
  for (let i = 0; i < 40; i++) {
    if (epson.bytes().toString('latin1').includes(text)) return;
    await new Promise((r) => setTimeout(r, 50));
  }
  throw new Error('printer did not receive: ' + text);
};

const api = async (p, opts = {}) => {
  const r = await fetch(BRIDGE + p, { ...opts, headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + TOKEN, ...(opts.headers || {}) } });
  return { status: r.status, body: await r.json() };
};
const waitJob = async (id) => {
  for (let i = 0; i < 40; i++) {
    const { body } = await api('/api/jobs/' + id);
    if (body.status === 'done' || body.status === 'failed') return body;
    await new Promise((r) => setTimeout(r, 150));
  }
  throw new Error('job did not finish');
};

(async () => {
  const epson = await startFakeEpson(9190);
  const bridge = spawn(process.execPath, [path.join(__dirname, '..', 'server.js')], { env: { ...process.env, TV_PRINT_CONFIG: cfgPath, TV_PRINT_TOKEN: TOKEN }, stdio: ['ignore', 'pipe', 'pipe'] });
  let log = ''; bridge.stdout.on('data', (d) => (log += d)); bridge.stderr.on('data', (d) => (log += d));
  await new Promise((r) => setTimeout(r, 600));
  const results = [];
  const check = async (name, fn) => { try { await fn(); results.push('PASS ' + name); } catch (e) { results.push('FAIL ' + name + ' :: ' + e.message); } };

  try {
    await check('health is open without token', async () => {
      const r = await fetch(BRIDGE + '/api/health'); assert.equal(r.status, 200);
    });
    await check('API rejects missing or wrong token', async () => {
      const r = await fetch(BRIDGE + '/api/printers'); assert.equal(r.status, 401);
      const r2 = await fetch(BRIDGE + '/api/printers', { headers: { Authorization: 'Bearer nope' } }); assert.equal(r2.status, 401);
    });
    await check('static app is served', async () => {
      const r = await fetch(BRIDGE + '/'); assert.equal(r.status, 200); assert.match(await r.text(), /TableVue/);
    });
    await check('path traversal blocked', async () => {
      const r = await fetch(BRIDGE + '/..%2fserver.js'); assert.notEqual(r.status, 200);
    });
    await check('status reports online and paper ok', async () => {
      const { body } = await api('/api/printers/check-desk/status');
      assert.equal(body.online, true); assert.equal(body.paperLow, false); assert.equal(body.paperOut, false);
    });
    await check('add printer validates IP and rejects public address', async () => {
      const bad = await api('/api/printers', { method: 'POST', body: JSON.stringify({ name: 'Bad', ip: '8.8.8.8' }) });
      assert.equal(bad.status, 422); assert.match(bad.body.error, /private LAN/);
    });
    await check('add printer succeeds and persists', async () => {
      const ok = await api('/api/printers', { method: 'POST', body: JSON.stringify({ name: 'Bar printer', ip: '192.168.10.61', port: 9100, paper: 58 }) });
      assert.equal(ok.status, 201); assert.equal(ok.body.printer.id, 'bar-printer');
      assert.match(fs.readFileSync(cfgPath, 'utf8'), /192\.168\.10\.61/);
      const del = await api('/api/printers/bar-printer', { method: 'DELETE' }); assert.equal(del.status, 200);
    });
    await check('check print reaches printer with guest, total and cut', async () => {
      epson.reset();
      const { status, body } = await api('/api/printers/check-desk/check', { method: 'POST', body: JSON.stringify({
        restaurant: 'Kilo Jeddah', date: 'Wed 25 Nov', time: '7:00p - 8:15p', guest: 'Ahmed Al-Rashidi', party: 4, table: 'T8', server: 'Layla', total: 310, managerComment: 'Loved the lamb' }) });
      assert.equal(status, 202);
      const job = await waitJob(body.id);
      assert.equal(job.status, 'done', job.error);
      await waitBytes(epson, 'Loved the lamb');
      const bytes = epson.bytes().toString('latin1');
      assert.ok(bytes.includes('Ahmed Al-Rashidi'), 'guest name printed');
      assert.ok(bytes.includes('310.00'), 'total printed');
      assert.ok(bytes.includes('Loved the lamb'), 'manager note printed');
      assert.ok(bytes.includes('\x1dV'), 'cut command present');
    });
    await check('test print works', async () => {
      epson.reset();
      const { body } = await api('/api/printers/check-desk/test', { method: 'POST' });
      const job = await waitJob(body.id); assert.equal(job.status, 'done', job.error);
      await waitBytes(epson, 'TableVue print test');
    });
    await check('unknown printer returns 404', async () => {
      const r = await api('/api/printers/nope/check', { method: 'POST', body: '{}' }); assert.equal(r.status, 404);
    });
    await check('offline printer marks job failed after retries', async () => {
      await api('/api/printers', { method: 'POST', body: JSON.stringify({ name: 'Ghost', ip: '127.0.0.1', port: 9999, paper: 80 }) });
      const { body } = await api('/api/printers/ghost/test', { method: 'POST' });
      const job = await waitJob(body.id);
      assert.equal(job.status, 'failed'); assert.equal(job.attempts, 3);
      await api('/api/printers/ghost', { method: 'DELETE' });
    });
    await check('ESC/POS builder: 58mm rows fit 32 columns', async () => {
      const rows = escpos.buildCheck({ guest: 'x'.repeat(50), total: 1 }, 58).toString('latin1').split('\n');
      rows.forEach((r) => assert.ok(r.replace(/\x1b./g, '').replace(/\x1d./g, '').replace(/[\x00-\x1f]/g, '').length <= 32, 'row too wide: ' + JSON.stringify(r)));
    });
  } finally {
    bridge.kill(); await epson.close();
  }
  results.forEach((r) => console.log(r));
  const failed = results.filter((r) => r.startsWith('FAIL')).length;
  console.log(failed ? `${failed} FAILED` : `All ${results.length} API checks passed`);
  if (failed) { console.log(log); process.exit(1); }
})();
