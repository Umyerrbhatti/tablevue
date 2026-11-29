// Check-in parity (core 1.5.0): portal v4 (TVCore.checkInByCode + count) vs iPad host server-aligned build
// (HostAPI.checkInByToken lookup + count). Same booking state -> same outcome, and after confirming a count,
// the same arrived_count and status. Outcome names differ by design (server codes on the iPad), so compare via MAP.
const { chromium } = require('playwright'); const fs = require('fs'); const path = require('path');
const PORTAL = path.join(__dirname, process.env.PAGE || 'portal-v4.html');
const IPAD = process.env.IPAD || path.join(__dirname, '../../host-scan-seat/ipad-host-full.html');
const CODE = 'PARITY7K2Q9M';
// portal outcome -> iPad (server) outcome
const MAP = { arrive: 'ready', partial: 'partial', already_arrived: 'already_arrived', already_seated: 'seated', completed: 'completed', refused: 'not_found', not_found: 'not_found', not_confirmed: 'not_confirmed', wrong_day: 'wrong_day' };
const cases = [
  ['confirmed, nobody in', { status: 'confirmed', arrived: 0 }, 2],
  ['partial 2 of 6, two more arrive', { status: 'arrived', arrived: 2, party: 6 }, 2],
  ['partial 2 of 6, rest arrive', { status: 'arrived', arrived: 2, party: 6 }, 4],
  ['all arrived', { status: 'arrived', arrived: 6, party: 6 }],
  ['booked (not confirmed)', { status: 'booked', arrived: 0 }],
  ['seated', { status: 'seated', arrived: 4, party: 4 }],
  ['completed', { status: 'completed', arrived: 4, party: 4 }],
  ['cancelled', { status: 'cancelled', arrived: 0 }],
  ['no-show', { status: 'no_show', arrived: 0 }],
];
(async () => {
  const b = await chromium.launch(); const errors = []; const out = [];
  async function open(file, inject, isPortal) {
    const p = await (await b.newContext({ viewport: { width: 1366, height: 900 } })).newPage();
    p.on('pageerror', e => errors.push(path.basename(file) + ': ' + e.message)); p.on('dialog', d => { errors.push('dialog'); d.dismiss(); });
    await p.clock.install({ time: new Date('2026-11-28T17:00:00Z') });
    await p.route(/fonts\.(googleapis|gstatic)/, r => r.abort());
    let html = fs.readFileSync(file, 'utf8'); const k = html.lastIndexOf(isPortal ? '})();' : '})();\n</script>');
    html = html.slice(0, k) + inject + '\n' + html.slice(k);
    await p.route('file://' + file, r => r.fulfill({ contentType: 'text/html', body: html }));
    if (isPortal) await p.route(/tablevue-core\.js|qrcode\.js/, r => r.fulfill({ contentType: 'text/javascript', body: fs.readFileSync(path.join(path.dirname(PORTAL), r.request().url().split('/').pop())) }));
    await p.goto('file://' + file); await p.waitForTimeout(300); return p;
  }
  for (const [name, st, confirm] of cases) {
    const ip = await open(IPAD, 'window.__T={S:S,HostAPI:HostAPI,TODAY:TODAY,render:render,newKey:newKey};', false);
    const a = await ip.evaluate(async ([st, CODE, confirm]) => { const { S, HostAPI, TODAY, newKey } = window.__T;
      S.res.forEach(r => { r.token = null; }); const r = S.res.find(x => x.date === TODAY && x.status === 'confirmed');
      Object.assign(r, { status: st.status, arrived: st.arrived, party: st.party || r.party, token: CODE, stage: null });
      const look = await HostAPI.checkInByToken(CODE); let after = null;
      if (confirm) { const c = await HostAPI.checkInByToken(CODE, confirm, newKey()); after = { result: c.result, arrived: r.arrived, status: r.status }; }
      return { name: r.name, party: r.party, look: look.result, after }; }, [st, CODE, confirm]);
    await ip.context().close();
    const pp = await open(PORTAL, 'window.__T={S:S,render:render,TODAY:TODAY};', true);
    await pp.click('.nav-item[data-screen=reservations]');
    const id = await pp.evaluate(([st, a, CODE]) => { const { S, render, TODAY } = window.__T; S.ALL.forEach(r => { r.token = null; });
      const r = S.res.find(x => x.date === TODAY && x.status === 'confirmed'); Object.assign(r, { status: st.status, arrived: st.arrived, party: a.party, name: a.name, token: CODE, stage: null }); render(); return r.id; }, [st, a, CODE]);
    await pp.fill('#ci-code', CODE); await pp.press('#ci-code', 'Enter'); await pp.waitForTimeout(50);
    const look = await pp.evaluate(() => window.__T.S.ci.result); let after = null;
    if (confirm) {
      const rem = await pp.evaluate(() => window.__T.S.ci.count);
      for (let i = 0; i < rem - confirm; i++) await pp.click('#ci-msg button[aria-label="Fewer arriving now"]');
      await pp.click('#ci-confirm');
      after = await pp.evaluate(id => { const r = window.__T.S.ALL.find(x => x.id === id); return { arrived: r.arrived, status: r.status, msg: document.getElementById('ci-msg').firstChild.textContent }; }, id);
    }
    await pp.context().close();
    const same = MAP[look] === a.look && (!confirm || (after.arrived === a.after.arrived && after.status === a.after.status));
    out.push({ name, same, ipad: a.look + (a.after ? ' → ' + a.after.arrived + '/' + a.party + ' ' + a.after.status : ''), portal: look + (after ? ' → ' + after.arrived + '/' + a.party + ' ' + after.status + ' | ' + after.msg : '') });
  }
  // keyboard: Enter looks up and focuses the count confirm; Enter again records; focus returns to the field
  const pp = await open(PORTAL, 'window.__T={S:S,render:render,TODAY:TODAY};', true); await pp.click('.nav-item[data-screen=reservations]');
  const id = await pp.evaluate(CODE => { const { S, render, TODAY } = window.__T; S.ALL.forEach(r => { r.token = null; }); const r = S.res.find(x => x.date === TODAY && x.status === 'confirmed'); r.token = CODE; r.arrived = 0; render(); return r.id; }, CODE);
  await pp.fill('#ci-code', CODE.toLowerCase()); await pp.press('#ci-code', 'Enter');
  const f1 = await pp.evaluate(() => document.activeElement && document.activeElement.id);
  await pp.keyboard.press('Enter');
  const kb = await pp.evaluate(id => { const r = window.__T.S.ALL.find(x => x.id === id); return { st: r.status, n: r.arrived, party: r.party, focus: document.activeElement && document.activeElement.id }; }, id);
  console.log((f1 === 'ci-confirm' && kb.st === 'arrived' && kb.n === kb.party && kb.focus === 'ci-code' ? 'PASS' : 'FAIL') + ' portal keyboard: Enter → count confirm focused, Enter → whole party arrived, focus back in field (' + f1 + ' ' + JSON.stringify(kb) + ')');
  await pp.click('#ci-undo');
  const un = await pp.evaluate(id => { const r = window.__T.S.ALL.find(x => x.id === id); return r.status + ':' + r.arrived + ':' + (r.log[0] || {}).txt; }, id);
  console.log((/^confirmed:0:.*host_error/.test(un) ? 'PASS' : 'FAIL') + ' portal Undo → record_arrival −n with host_error, back to confirmed (' + un + ')');
  await pp.setViewportSize({ width: 360, height: 760 }); await pp.fill('#ci-code', CODE); await pp.press('#ci-code', 'Enter');
  const ov = await pp.evaluate(() => document.documentElement.scrollWidth - innerWidth);
  console.log((ov <= 1 ? 'PASS' : 'FAIL') + ' portal check-in bar with count row at 360px: no horizontal overflow (' + ov + ')');
  await b.close();
  out.forEach(o => console.log((o.same ? 'SAME ' : 'DIFF ') + o.name + '\n     iPad:   ' + o.ipad + '\n     portal: ' + o.portal));
  console.log('\nJS errors: ' + errors.length); errors.forEach(e => console.log('  ' + e));
  console.log('PARITY: ' + out.filter(o => o.same).length + ' / ' + out.length);
})();
