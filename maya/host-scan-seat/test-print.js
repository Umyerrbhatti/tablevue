// Print bridge (Karim): production build — no token input, no sessionStorage token, no /api LAN calls, print falls back.
// Dev flag only on localhost/.local with ?devbridge=1.
const { chromium } = require('playwright'); const path = require('path'); const http = require('http'); const fs = require('fs');
const FILE = path.resolve(process.argv[2] || 'ipad-final.html');
(async () => {
  const b = await chromium.launch(); const res = []; const ok = (n, c, d) => { res.push(c); console.log((c ? 'PASS ' : 'FAIL ') + n + (d && !c ? ' — ' + d : '')); };
  async function run(url, pre) {
    const ctx = await b.newContext({ viewport: { width: 1180, height: 820 } }); const p = await ctx.newPage(); const calls = [], errs = [];
    p.on('request', r => { if (/\/api\//.test(r.url())) calls.push(r.url()); }); p.on('pageerror', e => errs.push(e.message));
    await p.route(/fonts\./, r => r.abort()); if (pre) await p.addInitScript(pre);
    await p.goto(url); await p.waitForTimeout(300);
    await p.locator('#rail .rl', { hasText: 'Printers' }).click(); await p.waitForTimeout(300);
    const r = await p.evaluate(() => ({ tokInput: !!document.querySelector('input[aria-label="Bridge access token"]'), ipForm: !!document.querySelector('input[aria-label="Printer IP address"]'),
      stored: (() => { try { return sessionStorage.getItem('tv_bridge_token'); } catch (e) { return 'ERR'; } })(), text: document.getElementById('content').textContent.slice(0, 200) }));
    return { p, ctx, r, calls, errs };
  }
  // production-like: file:// (not localhost) even with ?devbridge=1, with a token pre-planted in sessionStorage
  let t = await run('file://' + FILE + '?devbridge=1', () => { try { sessionStorage.setItem('tv_bridge_token', 'planted-secret'); } catch (e) {} });
  ok('prod: no token input, no add-by-IP form', !t.r.tokInput && !t.r.ipForm);
  ok('prod: planted sessionStorage token is cleared', t.r.stored === null, String(t.r.stored));
  ok('prod: printers screen explains the print agent', /print agent/.test(t.r.text));
  ok('prod: zero /api/* requests on Printers screen', t.calls.length === 0, t.calls.join(','));
  ok('prod: 0 JS errors', !t.errs.length, t.errs[0]); await t.ctx.close();
  // dev: localhost + ?devbridge=1 keeps the bridge UI
  const html = fs.readFileSync(FILE); const srv = http.createServer((q, s) => { if (q.url.startsWith('/api/')) { s.writeHead(200, { 'Content-Type': 'application/json' }); s.end('{"printers":[]}'); } else { s.writeHead(200, { 'Content-Type': 'text/html' }); s.end(html); } }).listen(0);
  const port = srv.address().port;
  t = await run('http://localhost:' + port + '/?devbridge=1');
  ok('dev (localhost + flag): bridge UI available', t.r.tokInput && t.r.ipForm);
  ok('dev: bridge calls go to /api', t.calls.length > 0); await t.ctx.close();
  t = await run('http://localhost:' + port + '/');
  ok('localhost without flag: bridge off', !t.r.tokInput && t.calls.length === 0); await t.ctx.close();
  srv.close(); await b.close(); console.log('FAILS: ' + res.filter(x => !x).length + ' / ' + res.length);
})();
