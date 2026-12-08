// Rami · MVP gate UI probes (red-first). Rules: lead 7 Dec + Tariq request-field rule.
const { chromium } = require('playwright'); const fs = require('fs'); const path = require('path');
const FILE = path.resolve(process.argv[2]);
(async () => {
  const src = fs.readFileSync(FILE, 'utf8'); const k = src.lastIndexOf('})();\n</script>');
  const html = src.slice(0, k) + 'window.__T={S:S,R:R,tbl:tbl,HostAPI:HostAPI,TODAY:TODAY,render:render,openTable:openTable,openRes:openRes,searchRes:searchRes,maskPhone:maskPhone,newKey:newKey,tableAt:tableAt,conflict:conflict};\n' + src.slice(k);
  const b = await chromium.launch(); const res = []; const ok = (n, c, d) => { res.push(c); console.log((c ? 'PASS ' : 'FAIL ') + n + (d && !c ? ' — ' + String(d).slice(0, 220) : '')); };
  const p = await (await b.newContext({ viewport: { width: 1180, height: 820 } })).newPage(); const errs = [];
  p.on('pageerror', e => errs.push(e.message)); p.on('dialog', d => d.dismiss());
  await p.clock.install({ time: new Date('2026-11-28T17:00:00Z') });
  await p.route(/fonts\./, r => r.abort()); await p.route('file://' + FILE, r => r.fulfill({ contentType: 'text/html', body: html }));
  await p.goto('file://' + FILE); await p.waitForTimeout(300);
  const close = () => p.evaluate(() => { const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); });
  const PH = '+966 55 987 6543', DIG = /9876543|987 6543|98 76 543|55\s?987/;
  const fx = await p.evaluate(PH => { const { S, TODAY, R, tableAt, conflict } = __T;
    const free = S.tables.filter(t => (t.kind || 'table') === 'table' && (t.floor || 'ground') === S.curFloor && !t.blocked && !t.dirty && tableAt(t, S.now).st === 'free' && t.seats >= 2 && t.seats <= 6 && !conflict(t.id, TODAY, S.now - 30, 200, null));
    const a = free[0], c = free[1], d = free[2];
    const r = R(TODAY, S.now - 30, 'Leakcheck Surname', PH, 2, [a.id], 'seated', { seatedAt: S.now - 25 }); r.arrived = 2; r.dur = 90;
    r.request = 'Severe sesame allergy, window seat';
    const u = R(TODAY, S.now + 40, 'Upcoming Booker', '+966 55 000 1111', 2, [c.id], 'confirmed', {});  // books table c in 40 min
    const occ = S.res.find(x => x.date === TODAY && x.status === 'seated' && x.id !== r.id && x.tables.length);
    S.view = 'floor'; __T.render(true); return { id: r.id, from: a.id, upcomingTable: c.id, free2: d && d.id, occ: occ && occ.tables[0] }; }, PH);
  const bodyLeaks = async () => p.evaluate(re => { const t = document.body.innerText + ' ' + [...document.querySelectorAll('input,textarea')].map(e => e.value).join(' ') + ' ' + [...document.querySelectorAll('[title],[aria-label]')].map(e => (e.getAttribute('title') || '') + ' ' + (e.getAttribute('aria-label') || '')).join(' ');
    return new RegExp(re).test(t); }, DIG.source);
  // P5 floor select popup content
  await p.evaluate(fx => __T.openTable(fx.from), fx); await p.waitForTimeout(80);
  const pop = await p.evaluate(() => { const o = document.getElementById('overlay'); return o && o.classList.contains('on') ? o.textContent.replace(/\s+/g, ' ') : ''; });
  ok('P5a floor select shows first name, not surname', /Leakcheck/.test(pop) && !/Surname/.test(pop), pop.slice(0, 200));
  ok('P5b floor select shows no phone digits', !DIG.test(pop), pop.slice(0, 200));
  ok('P5c floor select shows no request / allergy text (marker count only)', !/sesame|window seat/i.test(pop), pop.slice(0, 200));
  await close(); await p.evaluate(() => { __T.S.moveFor = null; __T.render(true); });
  // P3 move onto a table with an upcoming booking within the party's stay
  const mv = await p.evaluate(async fx => { const { S, HostAPI, newKey } = __T; const r = S.res.find(x => x.id === fx.id);
    const up = await HostAPI.moveTable(r, [fx.upcomingTable], newKey()).then(x => x.result, e => e.message);
    const occ = fx.occ ? await HostAPI.moveTable(r, [fx.occ], newKey()).then(x => x.result, e => e.message) : 'n/a';
    return { up, occ, stillOn: r.tables.join('+') }; }, fx);
  ok('P3 move onto a table booked within the party\'s stay is refused (table_conflict)', /conflict/i.test(mv.up) && mv.stillOn === fx.from, JSON.stringify(mv));
  ok('P4 move onto an occupied table is refused', /occupied/i.test(mv.occ) || mv.occ === 'n/a', JSON.stringify(mv));
  // P1/P2 search: masked everywhere; only trailing digits; <3 digits nothing
  const sr = await p.evaluate(() => { const s = __T.searchRes; const ids = q => s(q).filter(x => x.why === 'phone').map(x => x.r.name);
    return { last4: ids('6543'), two: ids('43'), prefix: ids('55987'), middle: ids('9876'), full: ids('966559876543') }; });
  ok('P2a phone search by last 4 digits finds the guest', sr.last4.includes('Leakcheck Surname'), JSON.stringify(sr));
  ok('P2b phone search with 2 digits matches nothing', sr.two.length === 0, JSON.stringify(sr));
  ok('P2c phone search by leading/middle digits does not match (no enumeration of masked digits)', !sr.prefix.includes('Leakcheck Surname') && !sr.middle.includes('Leakcheck Surname'), JSON.stringify(sr));
  await p.click('#rail .rl[aria-label="Dashboard"]'); await p.waitForTimeout(80);
  await p.fill('#dash-q', '6543'); await p.waitForTimeout(60);
  ok('P1a dashboard search: full phone never on screen', !(await bodyLeaks()));
  await p.click('#dash-sugg .resrow').catch(() => {}); await p.waitForTimeout(80);
  ok('P1b booking details opened from search: full phone never on screen (host role)', !(await bodyLeaks()), (await p.textContent('#drawer').catch(() => '')).slice(0, 200));
  // P6 details card: flagged request shows only a stub outside the allergy panel
  const dr = await p.evaluate(() => { const d = document.getElementById('drawer'); if (!d) return { txt: '' };
    const panel = d.querySelector('#al-move, .hcard, [data-allergy-panel]'); const all = d.innerText; const inPanel = panel ? panel.innerText : '';
    return { txt: all, outside: all.replace(inPanel, '') }; });
  ok('P6 details card: flagged request text (allergy) never shown outside the allergy panel', !/sesame/i.test(dr.outside), dr.outside.slice(0, 260));
  await p.evaluate(() => { if (window.closeDrawer) closeDrawer(); const d = document.getElementById('drawer'); d && d.classList.remove('on'); });
  // P7 unflagged request: never in search, tooltips, activity log
  const p7 = await p.evaluate(() => { const { S, TODAY, R } = __T; const r = R(TODAY, S.now + 120, 'Plain Request', '+966 55 222 3333', 2, [], 'confirmed', {}); r.request = 'Birthday cake surprise';
    __T.render(true); const hits = __T.searchRes('cake surprise').length; const tips = [...document.querySelectorAll('[title]')].some(e => /cake surprise/i.test(e.getAttribute('title')));
    const log = (r.log || []).some(l => /cake surprise/i.test(l.txt || l)); return { hits, tips, log }; });
  ok('P7a unflagged request text is not searchable', p7.hits === 0, JSON.stringify(p7));
  ok('P7b unflagged request text not in tooltips', !p7.tips, JSON.stringify(p7));
  ok('P7c unflagged request text not in the activity log', !p7.log, JSON.stringify(p7));
  // P8 check-in: phone lookup with 2 digits shows nothing; results masked
  await p.click('#rail .rl[aria-label="Check-in"]').catch(() => p.click('#rail .rl[aria-label="Check in"]')).catch(() => {}); await p.waitForTimeout(80);
  if (await p.locator('#ci-q').count()) { await p.fill('#ci-q', '43'); await p.waitForTimeout(60);
    ok('P8a check-in: 2-digit phone lookup lists nothing', !/Leakcheck/.test(await p.textContent('#ci-res').catch(() => '')));
    await p.fill('#ci-q', '6543'); await p.waitForTimeout(60);
    const ci = await p.evaluate(() => { const c = document.getElementById('ci-q').closest('section,main,.screen,.view,[id]') || document.body; return c.textContent + ' ' + [...c.querySelectorAll('input')].map(e => e.value).join(' '); });
    ok('P8b check-in screen never shows the full phone', !DIG.test(ci), ci.slice(0, 200)); }
  else ok('P8 check-in screen reachable', false, 'no #ci-q');
  // P1c/P1d role gate (lead 8 Dec, option B): host has no Show; manager/owner Show is logged without the number
  const roleCheck = async role => p.evaluate(async ([role, id]) => { const S = __T.S; S.user = Object.assign({}, S.user, { role });
    const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); __T.openRes(id); await new Promise(r => setTimeout(r, 80));
    const d = document.getElementById('drawer'); const btn = d && d.querySelector('.ph-show'); const before = (S.phoneReveals || []).length;
    let shown = ''; if (btn) { btn.click(); await new Promise(r => setTimeout(r, 40)); shown = (d.querySelector('.ph-val') || {}).textContent || ''; }
    const rev = (S.phoneReveals || []).slice(before); const logTxt = JSON.stringify(rev) + ' ' + JSON.stringify((S.log || []).slice(-3));
    return { hasShow: !!btn, shown, revealed: rev.length, numberInLog: /9876543|987 6543/.test(logTxt), drawer: d ? d.textContent.slice(0, 120) : '' }; }, [role, fx.id]);
  const hr = await roleCheck('host');
  ok('P1c host: no "Show" control, no full number in the details drawer', !hr.hasShow && !/9876543|987 6543/.test(hr.drawer), JSON.stringify(hr));
  const mr = await roleCheck('manager');
  ok('P1d manager: "Show" reveals the full number once and logs the reveal without the number', mr.hasShow && /987 6543|9876543/.test(mr.shown) && mr.revealed === 1 && !mr.numberInLog, JSON.stringify(mr));
  ok('0 no JS errors', !errs.length, errs[0]); await b.close(); console.log('FAILS: ' + res.filter(x => !x).length + ' / ' + res.length);
})();
