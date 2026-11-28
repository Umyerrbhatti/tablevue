// Check-in by typed code: portal v4 (TVCore.checkInByCode via the Reservations UI) vs iPad host v16 (lookupCode).
// Same booking state in both apps -> same message and same resulting status.
const { chromium } = require('playwright');
const path = require('path');
const PORTAL = 'file://' + path.join(__dirname, process.env.PAGE || 'portal-v4.html');
const IPAD = 'file://' + (process.env.IPAD || path.join(__dirname, '../v5/ipad16.html'));
const CODE = 'PARITY7K2Q9M';
const window_norm = require('./tablevue-core.js').normStatus;   // iPad v16 still stores legacy names
const cases = [
  ['confirmed today', { status: 'confirmed', day: 0 }, CODE],
  ['confirmed, lower-case + spaces', { status: 'confirmed', day: 0 }, '  ' + CODE.toLowerCase() + ' '],
  ['confirmed, full scanned link', { status: 'confirmed', day: 0 }, 'https://tablevue.app/r/' + CODE],
  ['confirmed tomorrow (wrong day)', { status: 'confirmed', day: 1 }, CODE],
  ['booked (not confirmed)', { status: 'booked', day: 0 }, CODE],
  ['already arrived', { status: 'arrived', day: 0 }, CODE],
  ['seated', { status: 'seated', day: 0 }, CODE],
  ['mid-meal (entree)', { status: 'entree', day: 0 }, CODE],
  ['completed (left)', { status: 'left', day: 0 }, CODE],
  ['cancelled, token kept', { status: 'cancelled', day: 0 }, CODE],
  ['no-show, token kept', { status: 'noshow', day: 0 }, CODE],
  ['cancelled via app (token revoked)', { status: 'confirmed', day: 0, cancelVia: true }, CODE],
  ['unknown code', { status: 'confirmed', day: 0 }, 'NOPE1234'],
  ['empty input', { status: 'confirmed', day: 0 }, ''],
];
(async () => {
  const browser = await chromium.launch();
  const errors = [];
  async function open(url) {
    const ctx = await browser.newContext({ viewport: { width: 1366, height: 900 } });
    const p = await ctx.newPage();
    p.on('pageerror', e => errors.push(url.slice(-20) + ': ' + e.message));
    p.on('dialog', d => { errors.push('dialog ' + d.message()); d.dismiss(); });
    await p.route(/fonts\.(googleapis|gstatic)/, r => r.abort());
    if (url === IPAD) {
      const fs = require('fs'); let html = fs.readFileSync(IPAD.slice(7), 'utf8');
      const k = html.lastIndexOf('})();\n</script>');
      html = html.slice(0, k) + 'window.__T={S:S,lookupCode:lookupCode,cancelRes:cancelRes,TODAY:TODAY,TOM:TOM};\n' + html.slice(k);
      await p.route(IPAD, r => r.fulfill({ contentType: 'text/html', body: html }));
    }
    if (url === PORTAL) {
      const fs = require('fs'); let html = fs.readFileSync(PORTAL.slice(7), 'utf8');
      const k = html.lastIndexOf('})();');
      html = html.slice(0, k) + 'window.__T={S:S,render:render,revokeToken:revokeToken,TODAY:TODAY,TOM:TOM};\n' + html.slice(k);
      await p.route(PORTAL, r => r.fulfill({ contentType: 'text/html', body: html }));
      await p.route(/tablevue-core\.js|qrcode\.js/, r => r.fulfill({ contentType: 'text/javascript', body: fs.readFileSync(path.join(__dirname, r.request().url().split('/').pop())) }));
    }
    await p.goto(url); await p.waitForTimeout(300);
    return p;
  }
  const out = [];
  for (const [name, st, input] of cases) {
    // iPad
    const ip = await open(IPAD);
    const a = await ip.evaluate(([st, input, CODE]) => {
      const { S, lookupCode, cancelRes, TODAY, TOM } = window.__T;
      S.res.forEach(r => { r.token = null; });
      const r = S.res.find(x => x.date === TODAY && ['booked', 'confirmed'].includes(x.status)) || S.res[0];
      r.status = st.status; r.date = st.day ? TOM : TODAY; r.token = CODE;
      if (st.cancelVia) cancelRes(r, 'cancelled', 'parity');
      const msg = document.createElement('div'); lookupCode(input, msg);
      return { msg: msg.textContent, status: r.status, name: r.name, party: r.party, tables: r.tables.join('+') };
    }, [st, input, CODE]);
    await ip.context().close();
    // Portal (through the real UI)
    const pp = await open(PORTAL);
    await pp.click('.nav-item[data-screen=reservations]');
    const setup = await pp.evaluate(([st, a, CODE]) => {
      const { S, render, revokeToken, TODAY, TOM } = window.__T;
      S.ALL.forEach(r => { r.token = null; });
      const r = S.res.find(x => x.date === TODAY && ['booked', 'confirmed'].includes(x.status)) || S.res[0];
      r.status = st.status; r.stage = null; window.TVCore.migrateStatus(r); r.date = st.day ? TOM : TODAY; r.token = CODE;
      r.name = a.name; r.party = a.party; r.tables = a.tables ? a.tables.split('+') : [];   // same guest, so messages compare 1:1
      if (st.cancelVia) { r.status = 'cancelled'; revokeToken(r); }
      render(); return r.id;
    }, [st, a, CODE]);
    await pp.fill('#ci-code', input);
    await pp.click('#ci-go');
    const b = await pp.evaluate(id => ({ msg: document.getElementById('ci-msg').firstChild.textContent, status: window.__T.S.ALL.find(r => r.id === id).status }), setup);
    await pp.context().close();
    const canon = x => window_norm(x); const same = a.msg === b.msg && canon(a.status) === b.status;
    out.push({ name, same, ipad: a.status + ' | ' + a.msg, portal: b.status + ' | ' + b.msg });
  }
  // portal keyboard path: Enter submits, focus returns to the field, booking row shows Arrived
  const pp = await open(PORTAL); await pp.click('.nav-item[data-screen=reservations]');
  const id = await pp.evaluate(CODE => { const { S, render, TODAY } = window.__T; S.ALL.forEach(r => { r.token = null; }); const r = S.res.find(x => x.date === TODAY && x.status === 'confirmed'); r.token = CODE; render(); return r.id; }, CODE);
  await pp.fill('#ci-code', CODE.toLowerCase()); await pp.press('#ci-code', 'Enter');
  const kb = await pp.evaluate(id => { const S = window.__T.S; return { st: S.ALL.find(r => r.id === id).status, focus: document.activeElement && document.activeElement.id, log: (S.ALL.find(r => r.id === id).log || []).map(l => l.t || l.text || l).join('|') }; }, id);
  console.log((kb.st === 'arrived' && kb.focus === 'ci-code' ? 'PASS' : 'FAIL') + ' portal Enter key checks in, focus stays in field (' + JSON.stringify(kb).slice(0, 160) + ')');
  await pp.setViewportSize({ width: 360, height: 760 });
  const ov = await pp.evaluate(() => document.documentElement.scrollWidth - innerWidth);
  console.log((ov <= 1 ? 'PASS' : 'FAIL') + ' portal check-in bar at 360px: no horizontal overflow (' + ov + ')');
  await browser.close();
  out.forEach(o => console.log((o.same ? 'SAME ' : 'DIFF ') + o.name + '\n     iPad:   ' + o.ipad + '\n     portal: ' + o.portal));
  console.log('\nJS errors: ' + errors.length); errors.forEach(e => console.log('  ' + e));
  console.log('PARITY: ' + out.filter(o => o.same).length + ' / ' + out.length);
})();
