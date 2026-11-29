// Portal check-in: lockout after 5 non-matching codes (30 s), audit rows without full codes, expired codes refused.
const { chromium } = require('playwright'); const fs = require('fs'); const path = require('path');
const PORTAL = 'file://' + path.join(__dirname, process.env.PAGE || 'portal-v4.html');
(async () => {
  const b = await chromium.launch(); const res = []; const ok = (n, c, d) => { res.push(c); console.log((c ? 'PASS ' : 'FAIL ') + n + (d && !c ? ' — ' + d : '')); };
  const ctx = await b.newContext({ viewport: { width: 1366, height: 900 } }); const p = await ctx.newPage(); const errs = [];
  p.on('pageerror', e => errs.push(e.message)); p.on('dialog', d => { errs.push('dialog'); d.dismiss(); });
  await p.clock.install({ time: new Date() });
  let html = fs.readFileSync(PORTAL.slice(7), 'utf8'); const k = html.lastIndexOf('})();');
  html = html.slice(0, k) + 'window.__T={S:S,render:render,TODAY:TODAY};\n' + html.slice(k);
  await p.route(PORTAL, r => r.fulfill({ contentType: 'text/html', body: html }));
  await p.route(/tablevue-core\.js|qrcode\.js/, r => r.fulfill({ contentType: 'text/javascript', body: fs.readFileSync(path.join(__dirname, r.request().url().split('/').pop())) }));
  await p.route(/fonts\./, r => r.abort());
  await p.goto(PORTAL); await p.click('.nav-item[data-screen=reservations]');
  const id = await p.evaluate(() => { const { S, render, TODAY } = __T; S.ALL.forEach(r => r.token = null); const r = S.res.find(x => x.date === TODAY && x.status === 'confirmed'); r.token = 'GOODCODE2345678'; render(); return r.id; });
  for (let i = 0; i < 4; i++) { await p.fill('#ci-code', 'WRONG' + i + 'XYZ'); await p.press('#ci-code', 'Enter'); }
  ok('4 wrong codes: not locked yet', !(await p.isDisabled('#ci-code')));
  await p.fill('#ci-code', 'WRONG4XYZ'); await p.press('#ci-code', 'Enter');
  ok('5th wrong code: input + button locked', await p.isDisabled('#ci-code') && await p.isDisabled('#ci-go'));
  ok('lock message says how long', /locked for 30 s/.test(await p.textContent('#ci-msg')), await p.textContent('#ci-msg'));
  const audit = await p.evaluate(() => __T.S.audit);
  ok('audit: 5 rows, all not_found', audit.length === 5 && audit.every(a => a.outcome === 'not_found'));
  ok('audit: no full codes stored', !JSON.stringify(audit).includes('WRONG0XYZ') && audit[0].codePrefix === 'WRO…');
  await p.clock.fastForward(31000); await p.waitForTimeout(100);
  ok('after 30 s: unlocked', !(await p.isDisabled('#ci-code')) && /try a code again/.test(await p.textContent('#ci-msg')));
  await p.fill('#ci-code', 'goodcode2345678'); await p.press('#ci-code', 'Enter');
  await p.click('#ci-confirm');
  ok('correct code after unlock: checked in', await p.evaluate(id => __T.S.ALL.find(r => r.id === id).status, id) === 'arrived');
  // expired: yesterday's booking with a live-looking token
  const exp = await p.evaluate(() => { const { S, render, TODAY } = __T; const r = S.res.find(x => x.status === 'confirmed' && x.token == null); const d = new Date(TODAY + 'T12:00:00'); d.setDate(d.getDate() - 1); r.date = d.toISOString().slice(0, 10); r.start = 12 * 60; r.token = 'OLDCODE23456789'; render(); return r.id; });
  await p.fill('#ci-code', 'OLDCODE23456789'); await p.press('#ci-code', 'Enter');
  ok('expired code refused with reason', /has expired/.test(await p.textContent('#ci-msg')) && await p.evaluate(id => __T.S.ALL.find(r => r.id === id).status, exp) === 'confirmed');
  ok('0 JS errors', !errs.length, errs[0]);
  await b.close(); console.log('FAILS: ' + res.filter(x => !x).length + ' / ' + res.length);
})();
