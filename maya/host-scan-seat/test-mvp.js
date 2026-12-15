// MVP 1–3 (Layla's plan, 7 Dec): floor move/combine + drag, dashboard + search, check-in. Additive screens.
const { chromium } = require('playwright'); const fs = require('fs'); const path = require('path');
const FILE = path.resolve(process.argv[2] || path.join(__dirname, 'ipad-host-full.html'));
(async () => {
  const src = fs.readFileSync(FILE, 'utf8'); const k = src.lastIndexOf('})();\n</script>');
  const html = src.slice(0, k) + 'window.__T={S:S,R:R,tbl:tbl,HostAPI:HostAPI,TODAY:TODAY,render:render,openTable:openTable,searchRes:searchRes,maskPhone:maskPhone,newKey:newKey,tableAt:tableAt,occupiedBy:occupiedBy,applyStatus:applyStatus,conflict:conflict,digitsOf:digitsOf,openRes:openRes,reqShown:reqShown,reqBrief:reqBrief,startSeating:startSeating,HealthAPI:HealthAPI};window.ALLERGY_RE_T=ALLERGY_RE;window.MOVE_LIVE=MOVE_RPC_LIVE;\n' + src.slice(k);
  const b = await chromium.launch(); const res = []; const ok = (n, c, d) => { res.push(c); console.log((c ? 'PASS ' : 'FAIL ') + n + (d && !c ? ' — ' + d : '')); };
  const p = await (await b.newContext({ viewport: { width: 1180, height: 820 } })).newPage(); const errs = [];
  p.on('pageerror', e => errs.push(e.message)); p.on('dialog', d => { errs.push('dialog'); d.dismiss(); });
  await p.clock.install({ time: new Date('2026-11-28T17:00:00Z') });
  await p.route(/fonts\./, r => r.abort()); await p.route('file://' + FILE, r => r.fulfill({ contentType: 'text/html', body: html }));
  await p.goto('file://' + FILE); await p.waitForTimeout(300);
  const close = () => p.evaluate(() => { const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); });
  // fixture: a seated party of 2 at a free 2–4 seat table, plus a free target table
  const fx = await p.evaluate(() => { const { S, TODAY, R, tableAt, conflict } = __T; const free = S.tables.filter(t => (t.kind || 'table') === 'table' && (t.floor || 'ground') === S.curFloor && !t.blocked && !t.dirty && tableAt(t, S.now).st === 'free' && t.seats >= 2 && t.seats <= 4 && !conflict(t.id, TODAY, S.now - 30, 150, null));
    const a = free[0], c = free.find(t => t.id !== a.id && t.seats >= 2), small = S.tables.find(t => (t.floor || 'ground') === S.curFloor && t.seats < 2);
    const r = R(TODAY, S.now - 30, 'Mover Guest', '+966 55 123 4567', 2, [a.id], 'seated', { seatedAt: S.now - 25 }); r.arrived = 2; r.dur = 90;
    const occ = S.res.find(x => x.date === TODAY && x.status === 'seated' && x.id !== r.id && x.tables.length);
    S.view = 'floor'; __T.render(true); return { id: r.id, from: a.id, to: c.id, occ: occ && occ.tables[0] }; });
  // ── 1. floor: select → move / combine
  await p.evaluate(fx => __T.openTable(fx.from), fx); await p.waitForTimeout(60);
  ok('1 tapping a seated table offers "Move party" and "Add table"', await p.isVisible('#tb-move') && await p.isVisible('#tb-combine'));
  const pop = await p.textContent('#overlay');
  ok('1 table popup shows first name, party, seated time only (no surname, no request, no tags)', /Mover · 2 guests/.test(pop) && /seated \d/.test(pop) && !pop.includes('Mover Guest'), pop.slice(0, 160));
  await p.click('#tb-move'); await p.waitForTimeout(80);
  const marks = await p.evaluate(fx => { const g = id => document.querySelector('svg.fsvg g.tbl[data-tid="' + id + '"]'); return { to: g(fx.to).getAttribute('data-seat'), occ: fx.occ && g(fx.occ) ? g(fx.occ).getAttribute('opacity') : 'n/a', bar: document.querySelector('.seatbar').textContent }; }, fx);
  ok('1 move mode: free target marked fit, occupied tables dimmed, banner names the party', marks.to === 'fit' && (marks.occ === '.22' || marks.occ === 'n/a') && /Tap a green table to move Mover Guest/.test(marks.bar), JSON.stringify(marks));
  if (fx.occ) { await p.click(`svg.fsvg g.tbl[data-tid="${fx.occ}"]`); await p.waitForTimeout(40);
    ok('1 tapping an occupied table explains why and does not select it', /is occupied/.test(await p.textContent('.seatbar')) && await p.locator('#move-go').count() === 0); }
  await p.click(`svg.fsvg g.tbl[data-tid="${fx.to}"]`); await p.waitForTimeout(40);
  ok('1 confirm strip "Move <guest> from A to B?"', (await p.textContent('.seatbar')).includes(`Move Mover Guest from ${fx.from} to ${fx.to}?`));
  await p.click('#move-go'); await p.waitForTimeout(80);
  let st = await p.evaluate(fx => { const r = __T.S.res.find(x => x.id === fx.id); return { t: r.tables.join('+'), dirty: __T.tbl(fx.from).dirty, log: r.log[0].txt, st: r.status }; }, fx);
  ok('1 moved via move_reservation_tables: tables updated, old table needs cleaning, status unchanged, logged', st.t === fx.to && st.dirty === true && st.st === 'seated' && /move_reservation_tables/.test(st.log), JSON.stringify(st));
  const call = await p.evaluate(() => (__T.S.moveCalls || []).slice(-1)[0]);
  ok('1 request matches move_reservation_tables(p_reservation, p_table_ids, p_idempotency_key, p_reason_code); flag off = stub', call && Object.keys(call).join(',') === 'p_reservation,p_table_ids,p_idempotency_key,p_reason_code' && call.p_reason_code === 'service_flow' && (await p.evaluate(() => window.MOVE_LIVE)) === false, JSON.stringify(call));
  ok('1 undo bar after a move', /moved to/.test(await p.textContent('#undo')));
  await p.click('#undo button'); await p.waitForTimeout(80);
  st = await p.evaluate(fx => __T.S.res.find(x => x.id === fx.id).tables.join('+'), fx);
  ok('1 undo moves the party back', st === fx.from, st);
  await p.evaluate(fx => { __T.tbl(fx.from).dirty = false; __T.tbl(fx.to).dirty = false; __T.render(true); }, fx);
  // combine
  await p.evaluate(fx => __T.openTable(fx.from), fx); await p.waitForTimeout(40); await p.click('#tb-combine'); await p.waitForTimeout(60);
  await p.click(`svg.fsvg g.tbl[data-tid="${fx.to}"]`); await p.waitForTimeout(40);
  ok('1 combine: confirm strip "Seat <guest> at A+B?"', (await p.textContent('.seatbar')).includes(`Seat Mover Guest at ${fx.from}+${fx.to}?`));
  await p.click('#move-go'); await p.waitForTimeout(60);
  ok('1 combined tables saved', (await p.evaluate(fx => __T.S.res.find(x => x.id === fx.id).tables.join('+'), fx)) === fx.from + '+' + fx.to);
  const rc = await p.evaluate(async fx => { const { S, HostAPI, newKey } = __T; const r = S.res.find(x => x.id === fx.id); const comb = (S.moveCalls || []).slice(-1)[0].p_reason_code;
    const undo = S.moveCalls.find(c => c.p_reason_code === 'staff_error') ? 'staff_error' : null;
    const old = await Promise.all(['host_move', 'combine_tables', 'host_undo_move'].map(c => HostAPI.moveTable(r, r.tables.slice(), newKey(), c).then(() => 'ok', e => e.message)));
    return { comb, undo, old }; }, fx);
  ok('1 reason codes from the server list: move service_flow, combine combine_party, undo staff_error; old codes refused', rc.comb === 'combine_party' && rc.undo === 'staff_error' && rc.old.every(x => x === 'invalid_reason_code'), JSON.stringify(rc));
  await p.evaluate(() => document.getElementById('undo').classList.remove('on'));
  // server rules for move_table
  const rules = await p.evaluate(async fx => { const { S, HostAPI, newKey, TODAY, R } = __T; const r = S.res.find(x => x.id === fx.id);
    const k = newKey(); const a = await HostAPI.moveTable(r, [fx.from], k, 'service_flow').then(x => x.result, e => e.message); const rep = await HostAPI.moveTable(r, [fx.from], k, 'service_flow').then(x => x.result, e => e.message);
    const cf = await HostAPI.moveTable(r, [fx.to], k, 'service_flow').then(x => x.result, e => e.message);
    const occ = fx.occ ? await HostAPI.moveTable(r, [fx.occ], newKey(), 'service_flow').then(x => x.result, e => e.message) : 'table_occupied';
    const c = R(TODAY, S.now + 60, 'Not Seated', '', 2, [], 'confirmed', {}); const ns = await HostAPI.moveTable(c, [fx.to], newKey(), 'service_flow').then(x => x.result, e => e.message);
    const big = R(TODAY, S.now - 10, 'Big Party', '', 12, [fx.from], 'seated', {}); big.arrived = 12; const tiny = await HostAPI.moveTable(big, [fx.to], newKey(), 'service_flow').then(x => x.result, e => e.message); big.status = 'completed';
    return { a, rep, cf, occ, ns, tiny }; }, fx);
  ok('1 move_reservation_tables rules: moves, replays same key, conflict on reuse, refuses occupied / not seated / too few seats',
    rules.a === 'moved' && rules.rep === 'replay' && rules.cf === 'idempotency_conflict' && rules.occ === 'table_occupied' && /only a seated/.test(rules.ns) && rules.tiny === 'not_enough_seats', JSON.stringify(rules));
  // drag
  await p.evaluate(fx => { __T.S.moveFor = null; __T.S.seatFor = null; __T.tbl(fx.to).dirty = false; __T.render(true); }, fx); await p.waitForTimeout(60);
  const box = async id => (await p.locator(`svg.fsvg g.tbl[data-tid="${id}"] circle.main`).boundingBox());
  const A = await box(fx.from), B = await box(fx.to);
  await p.mouse.move(A.x + A.width / 2, A.y + A.height / 2); await p.mouse.down(); await p.mouse.move(A.x + 40, A.y + 30, { steps: 4 }); await p.mouse.move(B.x + B.width / 2, B.y + B.height / 2, { steps: 6 }); await p.mouse.up(); await p.waitForTimeout(80);
  ok('1 drag a seated table onto a free one → move confirm with that table chosen', (await p.locator('#move-go').count()) === 1 && (await p.textContent('.seatbar')).includes(`to ${fx.to}?`), await p.textContent('.seatbar').catch(() => ''));
  ok('1 drag did not open the table popup', !(await p.isVisible('#tb-move')));
  await p.click('#move-cancel').catch(() => p.click('.seatbar button:has-text("Choose another")')); await p.evaluate(() => { __T.S.moveFor = null; __T.render(true); });
  // ── 2. dashboard + search
  await p.click('#rail .rl[aria-label="Dashboard"]'); await p.waitForTimeout(80);
  const tiles = await p.evaluate(() => { const { S, TODAY } = __T; const rs = S.res.filter(r => r.date === TODAY); const live = rs.filter(r => r.status !== 'cancelled' && r.status !== 'no_show');
    const v = f => +document.querySelector('.dtile[data-f="' + f + '"] .v').textContent;
    return { cov: v('all') === live.reduce((a, r) => a + r.party, 0), arr: v('arrived') === rs.filter(r => r.status === 'arrived').length, n: document.querySelectorAll('.dtile').length }; });
  ok('2 dashboard tiles: covers today and arrived match the bookings', tiles.cov && tiles.arr && tiles.n === 8, JSON.stringify(tiles));
  await p.click('.dtile[data-f="seated"]'); await p.waitForTimeout(40);
  const seatedRows = await p.evaluate(() => [...document.querySelectorAll('#dash-list .resrow')].map(e => __T.S.res.find(r => r.id === e.dataset.id).status));
  ok('2 tapping a tile filters the list (Seated)', seatedRows.length > 0 && seatedRows.every(s => s === 'seated'), seatedRows.join(','));
  const sr = await p.evaluate(fx => { const { searchRes, S, digitsOf } = __T; const r = S.res.find(x => x.id === fx.id); r.token = 'MVPCODE77';
    return { name: searchRes('mover')[0]?.why, phone: searchRes('4567')[0]?.r.id === r.id, code: searchRes('https://tablevue.app/r/mvpcode77')[0]?.why, table: searchRes(r.tables[0]).some(x => x.r.id === r.id && x.why === 'table'), mask: __T.maskPhone(r.phone), short: searchRes('45').filter(x => x.why === 'phone').length, inner: ['1234', '23456', digitsOf(r.phone)].map(q => searchRes(q).filter(x => x.why === 'phone' && x.r.id === r.id).length).join('') }; }, fx);
  ok('2 search: by name, phone last digits (≥3), booking code or link, table; phone shown masked', sr.name === 'name' && sr.phone && sr.code === 'code' && sr.table && sr.mask === '•••• 4567' && sr.short === 0, JSON.stringify(sr));
  ok('2 search: leading, middle or full digits never match (masked digits not searchable)', sr.inner === '000', JSON.stringify(sr));
  await p.fill('#dash-q', '4567'); await p.waitForTimeout(40);
  const sug = await p.textContent('#dash-sugg');
  ok('2 search box shows suggestions with masked phone, never the full number', /Mover Guest/.test(sug) && /•••• 4567/.test(sug) && !/123 4567/.test(sug), sug.slice(0, 120));
  await p.click('#dash-sugg .resrow'); await p.waitForTimeout(60);
  ok('2 picking a suggestion opens the booking', await p.isVisible('#drawer') && (await p.textContent('#drawer')).includes('Mover Guest'));
  await p.evaluate(() => { __T.S.drawer = null; __T.render(true); });
  // ── 3. check-in
  const ci = await p.evaluate(() => { const { S, TODAY, R } = __T; const c = R(TODAY, S.now + 15, 'Checkin Person', '+966 50 999 1212', 3, [], 'confirmed', {}); c.arrived = 0; c.token = 'CHKCODE55';
    const bk = R(TODAY, S.now + 20, 'Booked Only', '+966 50 777 0000', 2, [], 'booked', {}); return { c: c.id, bk: bk.id }; });
  await p.click('#rail .rl[aria-label="Check-in"]'); await p.waitForTimeout(80);
  ok('3 check-in screen focuses the lookup box', await p.evaluate(() => document.activeElement && document.activeElement.id === 'ci-q'));
  await p.fill('#ci-q', 'checkin pers'); await p.waitForTimeout(40);
  ok('3 name lookup lists the booking with a "Check in" action and masked phone', /Checkin Person/.test(await p.textContent('#ci-res')) && /•••• 1212/.test(await p.textContent('#ci-res')) && /Check in/.test(await p.textContent('#ci-res')));
  await p.click('#ci-res .resrow'); await p.waitForTimeout(80);
  ok('3 picking it opens the counted arrival sheet (no status change yet)', await p.isVisible('#gs-arrive') && await p.evaluate(id => __T.S.res.find(x => x.id === id).status, ci.c) === 'confirmed');
  await p.click('#overlay button[aria-label="Fewer arriving now"]'); await p.click('#gs-arrive'); await p.waitForTimeout(80);
  const a1 = await p.evaluate(id => { const r = __T.S.res.find(x => x.id === id); return r.status + ':' + r.arrived; }, ci.c);
  ok('3 record_arrival with a count (2 of 3) → arrived', a1 === 'arrived:2', a1);
  await p.evaluate(() => { __T.S.seatFor = null; __T.S.view = 'checkin'; document.getElementById('undo').classList.remove('on'); __T.render(true); }); await p.waitForTimeout(40);
  await p.fill('#ci-q', '1212'); await p.waitForTimeout(40);
  ok('3 phone lookup finds the same booking and now offers "Add arrivals"', /Add arrivals/.test(await p.textContent('#ci-res')));
  await p.fill('#ci-q', 'CHKCODE55'); await p.press('#ci-q', 'Enter'); await p.waitForTimeout(80);
  ok('3 code + Enter goes through check_in_by_token (partial: 1 more expected)', await p.isVisible('#gs-arrive') && (await p.textContent('#arr-n')) === '1');
  await close();
  await p.fill('#ci-q', 'booked only'); await p.waitForTimeout(40); await p.click('#ci-res .resrow'); await p.waitForTimeout(40);
  ok('3 a booking that is not confirmed is explained, not checked in', /not confirmed yet/.test(await p.textContent('#ci-msg')) && await p.evaluate(id => __T.S.res.find(x => x.id === id).status, ci.bk) === 'booked');
  await p.fill('#ci-q', 'zzzz nobody'); await p.waitForTimeout(40);
  ok('3 no match → guidance message', /No booking today matches/.test(await p.textContent('#ci-res')));
  // ── 3b. Karim's check-in contract: request shapes, device id, key per tap reused on retry, lockout
  await close();
  const cc = await p.evaluate(async () => { const { S, TODAY, R, HostAPI } = __T; const c = R(TODAY, S.now + 10, 'Contract Guest', '+966 50 111 2222', 4, [], 'confirmed', {}); c.arrived = 0; c.token = 'CONTRACT99';
    S.ciCalls = []; await HostAPI.checkInByToken('CONTRACT99'); return { look: S.ciCalls[0], id: c.id }; });
  ok('3b lookup sends only p_restaurant_id + p_token', Object.keys(cc.look).join(',') === 'p_restaurant_id,p_token', JSON.stringify(cc.look));
  await p.evaluate(() => { __T.S.view = 'checkin'; __T.render(true); }); await p.fill('#ci-q', 'CONTRACT99'); await p.press('#ci-q', 'Enter'); await p.waitForTimeout(80);
  ok('3b code path shows the first name only', /Guest · Contract$/.test((await p.textContent('#overlay .mh, #overlay h2, #overlay .modal-title').catch(() => '')) || '') || ((await p.textContent('#overlay')).includes('Contract') && !(await p.textContent('#overlay')).includes('Contract Guest')));
  await p.evaluate(() => { const H = __T.HostAPI, real = H.checkInByToken; let n = 0; window.__keys = []; H.checkInByToken = function (t, c, k) { if (c != null) window.__keys.push(k); if (c != null && n++ === 0) return Promise.reject(new Error('network error')); return real.apply(H, arguments); }; window.__realCI = real; });
  await p.click('#gs-arrive'); await p.waitForTimeout(60); await p.click('#gs-arrive'); await p.waitForTimeout(80);
  const keys = await p.evaluate(() => window.__keys.slice());
  const conf = await p.evaluate(() => { const c = __T.S.ciCalls.filter(q => q.p_count != null); return c[c.length - 1]; });
  ok('3b retry of the same Confirm tap reuses the idempotency key', keys.length === 2 && keys[0] === keys[1] && keys[0].length >= 8, keys.join(','));
  ok('3b confirm sends p_count, p_idempotency_key and a stable p_device_id', conf && conf.p_count === 4 && conf.p_idempotency_key === keys[1] && /^ipad-/.test(conf.p_device_id) && conf.p_device_id.length <= 64 && (await p.evaluate(() => __T.S.deviceId)) === conf.p_device_id, JSON.stringify(conf));
  await p.evaluate(() => { __T.HostAPI.checkInByToken = window.__realCI; }); await close();
  const ck = await p.evaluate(() => { const { S, TODAY, R } = __T; const c = R(TODAY, S.now + 10, 'Count Change', '', 3, [], 'confirmed', {}); c.arrived = 0; c.token = 'COUNTCHG1'; window.__k2 = []; const H = __T.HostAPI, real = window.__realCI; H.checkInByToken = function (t, cnt, k) { if (cnt == null) return real.apply(H, arguments); window.__k2.push(k); return Promise.reject(new Error('network error')); }; return c.id; });
  await p.evaluate(() => { __T.S.seatFor = null; __T.S.view = 'checkin'; document.getElementById('undo').classList.remove('on'); __T.render(true); }); await p.waitForTimeout(40);
  await p.fill('#ci-q', 'COUNTCHG1'); await p.press('#ci-q', 'Enter'); await p.waitForTimeout(60);
  await p.click('#gs-arrive'); await p.waitForTimeout(40); await p.click('#overlay button[aria-label="Fewer arriving now"]'); await p.click('#gs-arrive'); await p.waitForTimeout(40);
  const k2 = await p.evaluate(() => window.__k2.slice());
  ok('3b changing the count creates a new key (no idempotency_conflict)', k2.length === 2 && k2[0] !== k2[1], k2.join(','));
  await p.evaluate(() => { __T.HostAPI.checkInByToken = window.__realCI; }); await close();
  // lockout: 5 failures in 60 s → locked for 30 s, controls disabled, countdown; unlocks after
  await p.evaluate(() => { __T.S.view = 'today'; __T.render(true); }); await p.click('#q-scan'); await p.waitForTimeout(60);
  for (let i = 0; i < 5; i++) { await p.fill('#overlay input[aria-label="Guest code"]', 'WRONG' + i + 'XX'); await p.click('#scan-go'); await p.waitForTimeout(30); }
  await p.fill('#overlay input[aria-label="Guest code"]', 'CONTRACT99'); await p.click('#scan-go'); await p.waitForTimeout(60);
  const lk = await p.evaluate(() => ({ dis: document.querySelector('#overlay input[aria-label="Guest code"]').disabled && document.getElementById('scan-go').disabled, msg: document.querySelector('#overlay .avail').textContent }));
  ok('3b after 5 failed codes even a valid code returns locked: box disabled with a countdown', lk.dis && /paused for \d+ s/.test(lk.msg), JSON.stringify(lk));
  await p.clock.fastForward(31000); await p.waitForTimeout(80);
  ok('3b unlocks after 30 s', !(await p.isDisabled('#overlay input[aria-label="Guest code"]')) && /try a code again/.test(await p.textContent('#overlay .avail')));
  await close();
  // a11y on new screens
  for (const v of ['Dashboard', 'Check-in']) { await p.click(`#rail .rl[aria-label="${v}"]`); await p.waitForTimeout(60);
    const small = await p.evaluate(() => [...document.querySelectorAll('#content button,#content input')].filter(e => e.offsetParent).filter(e => e.getBoundingClientRect().height < 44).map(e => e.textContent.slice(0, 12) || e.id));
    ok('a11y ' + v + ': all controls ≥44px tall', small.length === 0, small.join(',')); }
  await p.setViewportSize({ width: 768, height: 1024 }); await p.click('#rail .rl[aria-label="Dashboard"]'); await p.waitForTimeout(60);
  ok('a11y Dashboard at 768px: no horizontal overflow', await p.evaluate(() => document.documentElement.scrollWidth - innerWidth) <= 1);
  // gap 2: seated table popup → "Complete and free table" (two taps, server rule kept)
  const g2 = await p.evaluate(async () => { const { S, openTable, render } = __T; S.view = 'floor'; render(true);
    const r = S.res.find(x => x.status === 'seated' && x.tables.length && x.arrived > 0); const tid = r.tables[0];
    openTable(tid); const b = document.getElementById('tb-complete'); if (!b) return { nob: true };
    b.click(); const armed = /Tap again/.test(b.textContent) && r.status === 'seated'; b.click(); await new Promise(z => setTimeout(z, 20));
    const done = r.status === 'completed' && __T.tbl(tid).dirty === true;
    const z = S.res.find(x => x.status === 'seated' && x.tables.length && x.id !== r.id); const za = z.arrived; z.arrived = 0; openTable(z.tables[0]);
    const b2 = document.getElementById('tb-complete'); b2.click(); b2.click(); await new Promise(q => setTimeout(q, 20)); const kept = z.status === 'seated'; z.arrived = za;
    const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); return { armed, done, kept }; });
  ok('gap2 seated popup: "Complete and free table" needs a second tap, completes and marks the table for cleaning; refused with no arrivals', g2.armed && g2.done && g2.kept, JSON.stringify(g2));
  // gap 3: Completed / Cancelled / Walk-ins views on the dashboard
  const g3 = await p.evaluate(() => { const { S, R, TODAY, render } = __T; R(TODAY, S.now + 30, 'Chip Walkin', '', 2, [], 'confirmed', { source: 'Walk-in' });
    const c = S.res.find(x => x.date === TODAY && x.status === 'confirmed' && x.name !== 'Chip Walkin'); c.status = 'cancelled';
    S.view = 'dash'; S.dashF = 'all'; render(true); const out = {};
    for (const [k, test] of [['completed', r => r.status === 'completed'], ['cancelled', r => r.status === 'cancelled'], ['walkin', r => r.source === 'Walk-in']]) {
      document.querySelector('#dash-more [data-f="' + k + '"]').click();
      const ids = [...document.querySelectorAll('#dash-list [data-id]')].map(e => e.getAttribute('data-id'));
      const want = S.res.filter(r => r.date === TODAY && test(r)).map(r => r.id);
      out[k] = ids.length === want.length && want.every(i => ids.includes(i)) && ids.length > 0 && document.querySelector('#dash-more [data-f="' + k + '"]').getAttribute('aria-pressed') === 'true'; }
    document.querySelector('#dash-more [data-f="walkin"]').click(); out.toggleOff = S.dashF === 'all'; return out; });
  ok('gap3 dashboard chips: Completed, Cancelled, Walk-ins list exactly those bookings; tapping again returns to All', g3.completed && g3.cancelled && g3.walkin && g3.toggleOff, JSON.stringify(g3));
  // gap 4: deposit status + tags on result rows, no request text
  const g4 = await p.evaluate(() => { const { S, R, TODAY, render } = __T; const r = R(TODAY, S.now + 45, 'Chip Deposit', '', 8, [], 'confirmed', {});
    r.dep = { status: 'collected', amount: 250 }; r.tags = ['VIP', 'Birthday', 'Allergy']; r.request = 'Quiet corner please';
    S.view = 'dash'; S.dashF = 'all'; render(true); const row = document.querySelector('#dash-list [data-id="' + r.id + '"]'); const t = row ? row.textContent : '';
    return { dep: /Deposit: Collected/.test(t), vip: /VIP/.test(t), bday: /Birthday/.test(t), noAllergyTag: !/Allergy/.test(t), noReq: !/Quiet corner/.test(t), h: row && row.getBoundingClientRect().height }; });
  ok('gap4 result row shows "Deposit: <status>" and tags (not the Allergy tag, never request text)', g4.dep && g4.vip && g4.bday && g4.noAllergyTag && g4.noReq, JSON.stringify(g4));
  // gap 5: combine shows a live seat count and how many more seats are needed
  const g5 = await p.evaluate(async () => { const { S, openTable, render, tbl, tableAt, conflict, TODAY } = __T; S.view = 'floor'; render(true);
    const r = S.res.find(x => x.status === 'seated' && x.tables.length === 1); const cur = tbl(r.tables[0]).seats;
    const free = S.tables.filter(t => !t.blocked && !t.dirty && tableAt(t, S.now).st === 'free' && !conflict(t.id, TODAY, S.now, 120, r.id)).sort((a, b) => a.seats - b.seats)[0];
    const keep = [r.party, r.arrived]; r.party = r.arrived = cur + free.seats + 2;
    openTable(r.tables[0]); document.getElementById('tb-combine').click(); await new Promise(z => setTimeout(z, 30));
    document.querySelector('svg.fsvg g.tbl[data-tid="' + free.id + '"]').dispatchEvent(new MouseEvent('click', { bubbles: true })); await new Promise(z => setTimeout(z, 30));
    const need = (document.getElementById('move-need') || {}).textContent || ''; const go = !!document.getElementById('move-go');
    document.getElementById('move-cancel') && document.getElementById('move-cancel').click(); [r.party, r.arrived] = keep; render(true);
    return { need, go, want: 'add 2 more' }; });
  ok('gap5 combine: live "<tables>: N seats for P · add M more" while short, and no confirm until enough', /seats for \d+ · add 2 more/.test(g5.need) && !g5.go, JSON.stringify(g5));
  // G4c (Rami/lead): health-like tags refused at creation; existing ones never shown or searched
  const g4c = await p.evaluate(async () => { const { S, R, TODAY, render, searchRes, openRes } = __T; const r = R(TODAY, S.now + 50, 'Tag Health', '', 2, [], 'confirmed', {}); r.tags = ['VIP', 'Peanut allergy'];
    S.view = 'dash'; S.dashF = 'all'; render(true); const row = document.querySelector('#dash-list [data-id="' + r.id + '"]').textContent;
    const hidden = !/Peanut/i.test(row) && /Health tag/.test(row) && /VIP/.test(row); const notSearch = !searchRes('peanut').some(x => x.r.id === r.id);
    openRes(r.id); const d = document.getElementById('drawer'); const inp = d.querySelector('input[aria-label="New tag"]'); const before = r.tags.length;
    inp.value = 'Gluten-free'; inp.nextSibling.click(); await new Promise(z => setTimeout(z, 20)); const refused = r.tags.length === before && /allerg/i.test(d.querySelector('.tag-err').textContent) && /dietary/i.test(d.querySelector('.tag-err').textContent) && !document.body.textContent.includes('Tag "Gluten-free" created');
    inp.value = 'Halal only'; inp.nextSibling.click(); await new Promise(z => setTimeout(z, 20)); const halalRefused = !r.tags.includes('Halal only');
    inp.value = 'حلال'; inp.nextSibling.click(); await new Promise(z => setTimeout(z, 20)); const halalArRefused = !r.tags.includes('حلال');
    const reqNotFlagged = !window.ALLERGY_RE_T.test('All our food is halal'); const call = (S.healthCalls || []).slice(-1)[0];
    inp.value = 'Window lover'; inp.nextSibling.click(); await new Promise(z => setTimeout(z, 10)); const okTag = r.tags.includes('Window lover');
    const drawerClean = !/Peanut/i.test(document.getElementById('drawer').textContent); S.drawer = null; render(true);
    return { hidden, notSearch, refused, okTag, drawerClean, halalRefused, halalArRefused, reqNotFlagged, call }; });
  ok('G4c health-like and religious-diet tags: refused when added ("Gluten-free", "Halal only", حلال; a halal request is not flagged), existing ones shown only as "Health tag" and not searchable; normal tags still work', g4c.hidden && g4c.notSearch && g4c.refused && g4c.okTag && g4c.drawerClean && g4c.halalRefused && g4c.halalArRefused && g4c.reqNotFlagged && g4c.call && Object.keys(g4c.call).join() === 'p_restaurant_id,p_text,p_context' && g4c.call.p_context === 'tag', JSON.stringify(g4c));
  // lead 10 Dec (final): halal/kosher/zabiha are TAG SCOPE ONLY — a request that mentions them is shown as normal and never flagged
  const rp = await p.evaluate(async () => { const { S, R, TODAY, render, reqShown, reqBrief, startSeating, HealthAPI } = __T;
    const r = R(TODAY, S.now - 5, 'Req Halal', '', 2, [], 'arrived', {}); r.arrived = 2; r.request = 'Zabiha meat only, window seat';
    const shown = reqShown(r), brief = reqBrief(r); startSeating(r); const seatMode = S.seatFor === r.id && !document.getElementById('overlay').classList.contains('on');
    S.seatFor = null; render(true); const a = await HealthAPI.checkHealthText('All our food is halal', 'request'); const call = S.healthCalls.slice(-1)[0];
    const al = R(TODAY, S.now - 5, 'Req Allergy', '', 2, [], 'arrived', {}); al.arrived = 2; al.request = 'Severe peanut allergy'; startSeating(al);
    const gated = S.seatFor !== al.id; const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); S.seatFor = null; render(true);
    return { shownAsIs: shown === r.request, noBrief: brief === '', seatMode, reqCtx: call.p_context, reqHit: a, gated }; });
  ok('request with halal/kosher/zabiha: not flagged, text shown as normal on the details card, seating not blocked; allergy requests still gate; check sends p_context', rp.shownAsIs && rp.noBrief && rp.seatMode && rp.reqCtx === 'request' && rp.reqHit === false && rp.gated, JSON.stringify(rp));
  // live path (Idris 32f4eb8): with HealthAPI.live and an injected client, the call is supabase.rpc('check_health_text', args) and the server answer rules
  const lv = await p.evaluate(async () => { const { HealthAPI } = __T; const calls = []; let answer = { data: true, error: null };
    window.TV_SUPABASE = { rpc: (fn, args) => { calls.push([fn, args]); return Promise.resolve(answer); } }; HealthAPI.live = true;
    const t1 = await HealthAPI.checkHealthText('Corner booth', 'tag');                       // server says true → hit, even for harmless text
    answer = { data: false, error: null }; const t2 = await HealthAPI.checkHealthText('Severe peanut allergy', 'request');   // server says false → no hit
    answer = { data: null, error: { code: 'TV429', message: 'rate_limited' } }; const t3 = await HealthAPI.checkHealthText('x', 'tag').then(() => 'ok', e => e.code + ':' + e.message);
    answer = { data: 'yes', error: null }; const t4 = await HealthAPI.checkHealthText('x', 'request');                 // non-boolean → no hit
    window.TV_SUPABASE = null; const t5 = await HealthAPI.checkHealthText('x', 'tag').then(() => 'ok', e => e.message);
    HealthAPI.live = false; return { t1, t2, t3, t4, t5, call0: calls[0], n: calls.length }; });
  ok('live check_health_text path: rpc("check_health_text", {p_restaurant_id, p_text, p_context}), server answer followed, error code kept, no client = refused', lv.t1 === true && lv.t2 === false && lv.t3 === 'TV429:rate_limited' && lv.t4 === false && lv.t5 === 'no_client' && lv.call0[0] === 'check_health_text' && Object.keys(lv.call0[1]).join() === 'p_restaurant_id,p_text,p_context' && lv.call0[1].p_context === 'tag' && lv.n === 4, JSON.stringify(lv));
  // gap 1 (Layla prototype): colour is never the only table-status signal
  const g1 = await p.evaluate(() => { const { S, render } = __T; document.getElementById('overlay').classList.remove('on'); S.view = 'floor'; S.moveFor = null; render(true);
    const G = { free: '○', reserved: '◐', arrived: '▲', seated: '●', dirty: '◍' }, W = { free: 'Available', reserved: 'Reserved', arrived: 'Arrived', seated: 'Occupied', dirty: 'Needs cleaning', blocked: 'Out of service' };
    const seen = {}, bad = [];
    document.querySelectorAll('g.tbl').forEach(g => { const al = g.getAttribute('aria-label'); const sub = g.querySelectorAll('text')[1].textContent;
      const k = Object.keys(W).find(k => al.includes(', ' + W[k])); if (!k) { bad.push(al); return; } seen[k] = 1;
      if (k !== 'blocked' && !sub.startsWith(G[k] + ' ')) bad.push(al + ' / ' + sub); if (k === 'blocked' && sub !== '✕') bad.push(al + ' / ' + sub); });
    const leg = [...document.querySelectorAll('.legend [role=listitem]')].map(e => e.textContent);
    const legOk = ['○ Available', '◐ Reserved', '▲ Arrived', '● Occupied', '◍ Cleaning', '✕ Out of service'].every(x => leg.includes(x));
    return { bad: bad.slice(0, 3), seen: Object.keys(seen).sort().join(','), legOk, leg }; });
  ok('gap1 every table tile has glyph + status word in aria-label (free/reserved/seated/dirty/blocked seen), legend has glyphs', !g1.bad.length && g1.legOk && /blocked/.test(g1.seen) && /dirty/.test(g1.seen) && /free/.test(g1.seen) && /seated/.test(g1.seen) && /reserved|arrived/.test(g1.seen), JSON.stringify(g1));
  ok('0 no JS errors', !errs.length, errs[0]);
  await b.close(); console.log('FAILS: ' + res.filter(x => !x).length + ' / ' + res.length);
})();
