// Rami · Layla prototype gaps 2-5 (lead 9 Dec): edge checks beyond Maya's test-mvp.
const { chromium } = require('playwright'); const fs = require('fs'); const path = require('path');
const FILE = path.resolve(process.argv[2]);
(async () => {
  const src = fs.readFileSync(FILE, 'utf8'); const k = src.lastIndexOf('})();\n</script>');
  const html = src.slice(0, k) + 'window.__T={S:S,R:R,tbl:tbl,TODAY:TODAY,render:render,openTable:openTable,tableAt:tableAt,conflict:conflict,searchRes:searchRes};\n' + src.slice(k);
  const b = await chromium.launch(); const res = []; const ok = (n, c, d) => { res.push(c); console.log((c ? 'PASS ' : 'FAIL ') + n + (d && !c ? ' — ' + String(d).slice(0, 260) : '')); };
  const p = await (await b.newContext({ viewport: { width: 1180, height: 820 } })).newPage(); const errs = [];
  p.on('pageerror', e => errs.push(e.message)); p.on('dialog', d => d.dismiss());
  await p.clock.install({ time: new Date('2026-11-28T17:00:00Z') });
  await p.route(/fonts\./, r => r.abort()); await p.route('file://' + FILE, r => r.fulfill({ contentType: 'text/html', body: html }));
  await p.goto('file://' + FILE); await p.waitForTimeout(300);
  const close = () => p.evaluate(() => { const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); });
  // G2 two-tap complete: arm resets on reopen; one tap never completes; arm on table A never completes table B
  const g2 = await p.evaluate(async () => { const { S, openTable, render } = __T; S.view = 'floor'; render(true);
    const seated = S.res.filter(x => x.status === 'seated' && x.tables.length && x.arrived > 0); const a = seated[0], bb = seated[1];
    const ov = () => { const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); };
    openTable(a.tables[0]); document.getElementById('tb-complete').click(); const oneTap = a.status; ov();
    openTable(a.tables[0]); const rearmed = /Tap again/.test(document.getElementById('tb-complete').textContent); ov();
    openTable(a.tables[0]); document.getElementById('tb-complete').click(); ov();
    openTable(bb.tables[0]); document.getElementById('tb-complete').click(); await new Promise(z => setTimeout(z, 20)); const bAfterOne = bb.status; const aAfter = a.status; ov();
    return { oneTap, rearmed, bAfterOne, aAfter, ids: [a.id, bb.id] }; });
  ok('G2a one tap never completes (first tap only arms)', g2.oneTap === 'seated', JSON.stringify(g2));
  ok('G2b closing and reopening the popup disarms the button', !g2.rearmed, JSON.stringify(g2));
  ok('G2c an arm on one table never completes another table or carries over', g2.bAfterOne === 'seated' && g2.aAfter === 'seated', JSON.stringify(g2));
  // G3 chips: text label + aria-pressed toggles; not colour only
  await p.click('#rail .rl[aria-label="Dashboard"]'); await p.waitForTimeout(80);
  const g3 = await p.evaluate(async () => { const chips = [...document.querySelectorAll('#app [data-f][aria-pressed], .dtile[data-f], .tab[data-f]')];
    const unl = chips.filter(c => !(c.textContent || '').trim() && !c.getAttribute('aria-label')).length;
    const c = chips.find(x => /Completed/.test(x.textContent)) || chips[1]; c.click(); await new Promise(z => setTimeout(z, 30));
    const c2 = [...document.querySelectorAll('[data-f]')].find(x => x.dataset.f === c.dataset.f && x.getAttribute('aria-pressed')); const pressed = c2 && c2.getAttribute('aria-pressed');
    return { n: chips.length, unlabelled: unl, pressed, f: c.dataset.f }; });
  ok('G3a every filter chip has a text label', g3.n > 0 && g3.unlabelled === 0, JSON.stringify(g3));
  ok('G3b the active chip reports aria-pressed="true"', g3.pressed === 'true', JSON.stringify(g3));
  // G4 result rows: deposit + tags; never request text (flagged or not), never health tags, never full phone
  const g4 = await p.evaluate(() => { const { S, R, TODAY, render, searchRes } = __T;
    const a = R(TODAY, S.now + 90, 'Rowcheck Alpha', '+966 55 111 2233', 2, [], 'confirmed', {}); a.request = 'Birthday surprise cake'; a.tags = ['VIP', 'Peanut allergy', 'Gluten-free'];
    const c = R(TODAY, S.now + 95, 'Rowcheck Beta', '+966 55 111 4455', 2, [], 'confirmed', {}); c.request = 'Severe sesame allergy'; c.tags = ['Regular'];
    S.dashF = 'all'; render(true); return 1; });
  await p.fill('#dash-q', 'Rowcheck'); await p.waitForTimeout(80);
  const rows = await p.evaluate(() => [...document.querySelectorAll('#dash-sugg .resrow, #dash-list .resrow')].filter(e => /Rowcheck/.test(e.textContent)).map(e => e.textContent).join(' | '));
  ok('G4a result rows found (setup)', /Rowcheck Alpha/.test(rows) && /Rowcheck Beta/.test(rows), rows.slice(0, 200));
  ok('G4b no request text on result rows (unflagged or flagged)', !/Birthday surprise|sesame/i.test(rows), rows.slice(0, 260));
  ok('G4c no health text through custom tags ("Peanut allergy", "Gluten-free")', !/peanut|gluten/i.test(rows), rows.slice(0, 260));
  ok('G4d ordinary tags shown (VIP / Regular)', /VIP/.test(rows) && /Regular/.test(rows), rows.slice(0, 200));
  ok('G4e no full phone on result rows', !/111 ?2233|1112233|111 ?4455/.test(rows), rows.slice(0, 200));
  await p.fill('#dash-q', ''); 
  // G5 live seat hint: updates as tables are added; confirm appears at exactly enough seats
  await p.click('#rail .rl[aria-label="Floor"]').catch(() => {}); await p.waitForTimeout(60);
  const g5 = await p.evaluate(async () => { const { S, openTable, render, tbl, tableAt, conflict, TODAY } = __T; S.view = 'floor'; render(true);
    const r = S.res.find(x => x.status === 'seated' && x.tables.length === 1); const cur = tbl(r.tables[0]).seats;
    const free = S.tables.filter(t => !t.blocked && !t.dirty && tableAt(t, S.now).st === 'free' && !conflict(t.id, TODAY, S.now, 120, r.id)).sort((a, b) => a.seats - b.seats);
    const f1 = free[0]; const keep = [r.party, r.arrived]; r.party = r.arrived = cur + f1.seats;     // exactly enough with one added table
    openTable(r.tables[0]); document.getElementById('tb-combine').click(); await new Promise(z => setTimeout(z, 30));
    const ne = document.getElementById('move-need'); const before = (ne || {}).textContent || ''; const live = ne ? ne.getAttribute('aria-live') : null; const role = ne ? ne.getAttribute('role') : null;
    document.querySelector('svg.fsvg g.tbl[data-tid="' + f1.id + '"]').dispatchEvent(new MouseEvent('click', { bubbles: true })); await new Promise(z => setTimeout(z, 30));
    const after = (document.getElementById('move-need') || {}).textContent || ''; const go = !!document.getElementById('move-go');
    document.getElementById('move-cancel') && document.getElementById('move-cancel').click(); [r.party, r.arrived] = keep; render(true);
    return { before, after, go, live, role }; });
  ok('G5a while short, the hint names tables, seats, party and the shortfall', /\d+ seats for \d+ · add \d+ more/.test(g5.before), JSON.stringify(g5));
  ok('G5b at exactly enough seats: no "add N more", confirm available', !/add \d+ more/.test(g5.after) && g5.go, JSON.stringify(g5));
  ok('G5c the hint is announced to screen readers (role=status, aria-live=polite)', g5.live === 'polite' && g5.role === 'status', JSON.stringify(g5));
  ok('0 no JS errors', !errs.length, errs[0]); await b.close(); console.log('FAILS: ' + res.filter(x => !x).length + ' / ' + res.length);
})();
