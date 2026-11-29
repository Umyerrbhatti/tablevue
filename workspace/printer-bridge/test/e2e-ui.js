'use strict';
const { spawn } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { chromium } = require('playwright');
const { startFakeEpson } = require('./fake-epson');

const TOKEN = 'test-token-1234567890';
const PORT = 8099;
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'tv-e2e-'));
const cfgPath = path.join(dir, 'config.json');
fs.writeFileSync(cfgPath, JSON.stringify({ port: PORT, host: '127.0.0.1', staticDir: path.join(__dirname, '..', 'public'), allowLoopback: true,
  printers: [{ id: 'check-desk', name: 'Host stand Epson TM-T20', ip: '127.0.0.1', port: 9190, paper: 80, cut: true, drawer: false }] }));

(async () => {
  const epson = await startFakeEpson(9190);
  const bridge = spawn(process.execPath, [path.join(__dirname, '..', 'server.js')], { env: { ...process.env, TV_PRINT_CONFIG: cfgPath, TV_PRINT_TOKEN: TOKEN }, stdio: 'ignore' });
  await new Promise((r) => setTimeout(r, 600));
  const out = [];
  const step = async (name, fn) => { try { await fn(); out.push('ok   ' + name); } catch (e) { out.push('FAIL ' + name + ' :: ' + e.message.split('\n')[0]); } };
  const browser = await chromium.launch();
  const errors = [];
  try {
    const page = await browser.newPage({ viewport: { width: 1180, height: 820 } });
    page.on('pageerror', (e) => errors.push(e.message));
    await page.goto(`http://127.0.0.1:${PORT}/host.html`);
    await step('printers screen connects with token', async () => {
      await page.click('.rl[title="Printers"]');
      await page.fill('input[aria-label="Bridge access token"]', TOKEN);
      await page.click('.btn:text-is("Connect")');
      await page.waitForSelector('text=Host stand Epson TM-T20', { timeout: 5000 });
    });
    await step('status check shows Online', async () => {
      await page.click('.btn:text-is("Check status")');
      await page.waitForSelector('.badge:text-is("Online")', { timeout: 5000 });
    });
    await step('test print reaches printer', async () => {
      epson.reset();
      await page.click('.btn:text-is("Test print")');
      for (let i = 0; i < 40 && !epson.bytes().toString('latin1').includes('TableVue print test'); i++) await new Promise((r) => setTimeout(r, 100));
      if (!epson.bytes().toString('latin1').includes('TableVue print test')) throw new Error('no test receipt at printer');
    });
    await step('add a second printer by IP is validated', async () => {
      await page.fill('input[aria-label="Printer name"]', 'Bar');
      await page.fill('input[aria-label="Printer IP address"]', '8.8.8.8');
      await page.click('.btn:text-is("Add printer")');
      await page.waitForSelector('text=private', { timeout: 3000 }).catch(() => {});
      const msg = await page.textContent('.ferr');
      if (!/LAN IP/.test(msg)) throw new Error('no LAN validation: ' + msg);
    });
    await step('check dialog prints guest check to the Epson', async () => {
      await page.click('.rl[title="Reservations"]');
      await page.click('tr.r:has-text("Ahmed")');
      await page.click('#drawer .btn:text-is("Print check")');
      await page.waitForSelector('#overlay select[aria-label="Printer"]', { timeout: 5000 });
      await page.fill('#overlay textarea', 'Loved the lamb; ask about private dining');
      await page.locator('#overlay textarea').blur();
      epson.reset();
      await page.click('.btn:text-is("Print on thermal printer")');
      for (let i = 0; i < 40 && !epson.bytes().toString('latin1').includes('Loved the lamb'); i++) await new Promise((r) => setTimeout(r, 100));
      const bytes = epson.bytes().toString('latin1');
      if (!bytes.includes('Ahmed Al-Rashidi')) throw new Error('guest not printed');
      if (!bytes.includes('Loved the lamb')) throw new Error('manager note not printed');
      if (!bytes.includes('\x1dV')) throw new Error('no cut');
    });
    await step('bridge down falls back to browser print message', async () => {
      const offline = await browser.newPage();
      await offline.goto('file://' + path.join(__dirname, '..', 'public', 'host.html'));
      await offline.click('.rl[title="Printers"]');
      await offline.waitForSelector('text=Printer bridge not reachable', { timeout: 5000 });
      await offline.close();
    });
  } finally {
    await browser.close();
    bridge.kill();
    await epson.close();
  }
  out.forEach((l) => console.log(l));
  console.log(errors.length ? 'JS errors: ' + errors.join(' | ') : 'no JS errors');
  if (out.some((l) => l.startsWith('FAIL')) || errors.length) process.exit(1);
})();
