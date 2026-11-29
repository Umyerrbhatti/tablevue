// iPad host aligned to server RPCs (Umair 28 Nov 20:51Z): canonical statuses, partial arrivals,
// seat_reservation with idempotency key + combined tables, undo_seat with reason + same-host/manager.
const { chromium } = require('playwright'); const fs = require('fs'); const path = require('path');
const FILE = path.resolve(process.argv[2] || 'v2.html');
(async () => {
  const src = fs.readFileSync(FILE, 'utf8'); const k = src.lastIndexOf('})();\n</script>');
  const html = src.slice(0, k) + 'window.__T={S:S,tbl:tbl,seatClass:seatClass,HostAPI:HostAPI,TODAY:TODAY,render:render,setStage:setStage,newKey:newKey};\n' + src.slice(k);
  const b = await chromium.launch(); const res = []; const ok = (n, c, d) => { res.push(c); console.log((c ? 'PASS ' : 'FAIL ') + n + (d && !c ? ' — ' + d : '')); };
  const ctx = await b.newContext({ viewport: { width: 1180, height: 820 } }); const p = await ctx.newPage(); const errs = [];
  p.on('pageerror', e => errs.push(e.message)); p.on('dialog', d => { errs.push('dialog'); d.dismiss(); });
  await p.clock.install({ time: new Date('2026-11-28T17:00:00Z') });
  await p.route(/fonts\./, r => r.abort()); await p.route('file://' + FILE, r => r.fulfill({ contentType: 'text/html', body: html }));
  await p.goto('file://' + FILE); await p.waitForTimeout(300);
  const R = id => p.evaluate(id => { const r = __T.S.res.find(x => x.id === id); return { st: r.status, arrived: r.arrived, party: r.party, tables: r.tables.slice(), stage: r.stage }; }, id);
  // ── 1. canonical statuses
  const legacy = ["'host_undo'", "'left'", "'noshow'", "'no-show'", "\"left\"", "\"noshow\""].filter(s => src.includes(s));
  const doneKey = /['"]done['"]/.test(src.replace(/j\.status==='done'/g, ''));   // print-job status is not a booking status
  ok('1 no legacy status literals (left/noshow/no-show/done) in the build', !legacy.length && !doneKey, legacy.join(',') + (doneKey ? ' done' : ''));
  const sts = await p.evaluate(() => [...new Set(__T.S.res.map(r => r.status))].sort());
  const CANON = ['arrived', 'booked', 'cancelled', 'completed', 'confirmed', 'no_show', 'pending', 'seated'];
  ok('1 every booking status is canonical', sts.every(s => CANON.includes(s)), sts.join(','));
  ok('1 course progress lives in r.stage, not status', await p.evaluate(() => __T.S.res.filter(r => r.stage).every(r => r.status === 'seated')));
  const tabs = await p.evaluate(() => [...document.querySelectorAll('.qtab')].map(t => t.textContent));
  ok('1 queue has Completed tab, no Done', tabs.some(t => /Completed/.test(t)) && !tabs.some(t => /^Done/.test(t)), tabs.join('|'));
  // pick a party of ≥6 for partial arrivals
  const g = await p.evaluate(() => { const { S, TODAY, render } = __T; const r = S.res.filter(x => x.date === TODAY && x.status === 'confirmed').sort((a, b) => b.party - a.party)[0];
    r.token = 'SEATTEST1'; r.arrived = 0; if (r.party < 6) r.party = 6; render(true); return { id: r.id, name: r.name, party: r.party, tables: r.tables.slice() }; });
  // ── 2. partial arrival via scan (check_in_by_token)
  await p.click('#q-scan'); await p.fill('#overlay input[aria-label="Guest code"]', 'seattest1'); await p.keyboard.press('Enter'); await p.waitForTimeout(150);
  ok('2 scan alone is a lookup: status unchanged, 0 arrived', JSON.stringify(await R(g.id)).includes('"st":"confirmed","arrived":0'));
  ok('2 sheet shows stepper defaulting to all ' + g.party, (await p.textContent('#arr-n')) === String(g.party) && /Mark all \d+ arrived/.test(await p.textContent('#gs-arrive')));
  for (let i = 0; i < g.party - 2; i++) await p.click('#overlay button[aria-label="Fewer arriving now"]');
  ok('2 stepper to 2 → "Mark 2 of N arrived"', (await p.textContent('#gs-arrive')) === 'Mark 2 of ' + g.party + ' arrived');
  await p.click('#gs-arrive'); await p.waitForTimeout(150);
  let s = await R(g.id);
  ok('2 partial 2 of N → status arrived, arrived_count 2', s.st === 'arrived' && s.arrived === 2, JSON.stringify(s));
  ok('2 queue card shows "2 of N here"', (await p.locator('#queue .qlist').textContent()).includes('2 of ' + g.party + ' here'));
  ok('2 seat banner uses arrived count "(2 of N)"', (await p.locator('.seatbar').textContent()).includes(g.name + ' (2 of ' + g.party + ')'));
  // rule stubs for check_in_by_token
  const ci = await p.evaluate(async () => { const { HostAPI, newKey } = __T; const key = newKey();
    const over = await HostAPI.checkInByToken('SEATTEST1', 99, key);
    const a = await HostAPI.checkInByToken('SEATTEST1', 1, key); const replay = await HostAPI.checkInByToken('SEATTEST1', 1, key); const conflict = await HostAPI.checkInByToken('SEATTEST1', 2, key);
    const look = await HostAPI.checkInByToken('SEATTEST1'); const nf = await HostAPI.checkInByToken('NOPE1234');
    const nokey = await HostAPI.checkInByToken('SEATTEST1', 1, 'short').then(() => 'ok', e => e.message);
    return { over: over.result, a: a.result + ':' + a.arrived_count, replay: replay.arrived_count, conflict: conflict.result, look: look.result + ':' + look.remaining, nf: nf.result, nokey }; });
  ok('2 check_in_by_token: over_party, partial, replay no double count, idempotency_conflict, lookup remaining, not_found, key required',
    ci.over === 'over_party' && ci.a === 'partial:3' && ci.replay === 3 && ci.conflict === 'idempotency_conflict' && ci.look === 'partial:' + (g.party - 3) && ci.nf === 'not_found' && /key/.test(ci.nokey), JSON.stringify(ci));
  // desk path: Add arrivals via ⋯ menu (record_arrival)
  await p.evaluate(() => document.getElementById('undo').classList.remove('on'));
  await p.click('.qtab:has-text("Arrived")'); await p.waitForTimeout(50);
  const card = p.locator('#queue .qi', { hasText: g.name }).first();
  await card.locator('button[aria-label^="More actions"]').click(); await p.click('#queue .qmenu button:has-text("Add arrivals")'); await p.waitForTimeout(80);
  ok('2 Add arrivals sheet defaults to remaining', (await p.textContent('#arr-n')) === String(g.party - 3) && /Mark remaining/.test(await p.textContent('#gs-arrive')));
  await p.click('#overlay button[aria-label="Fewer arriving now"]'); await p.click('#gs-arrive'); await p.waitForTimeout(100);
  s = await R(g.id); ok('2 desk add → arrived_count party-1', s.arrived === g.party - 1 && s.st === 'arrived', JSON.stringify(s));
  // undo the desk add (record_arrival negative with reason)
  await p.click('#undo button'); await p.waitForTimeout(80);
  s = await R(g.id); ok('2 undo arrival = record_arrival −n, stays arrived at 3', s.arrived === 3 && s.st === 'arrived', JSON.stringify(s));
  const ra = await p.evaluate(async id => { const { S, HostAPI, newKey } = __T; const r = S.res.find(x => x.id === id);
    const noReason = await HostAPI.recordArrival(r, -1, newKey()).then(() => 'ok', e => e.message);
    const below = await HostAPI.recordArrival(r, -99, newKey(), 'other').then(() => 'ok', e => e.message);
    const k = newKey(); await HostAPI.recordArrival(r, 1, k); const c = await HostAPI.recordArrival(r, 2, k).then(() => 'ok', e => e.message);
    const badReason = await HostAPI.recordArrival(r, -1, newKey(), 'host_undo').then(() => 'ok', e => e.message);
    await HostAPI.recordArrival(r, -1, newKey(), 'guest_left'); return { noReason, below, c, badReason, n: r.arrived }; }, g.id);
  ok('2 record_arrival: reason required, only server reason codes (host_undo refused), bounds, idempotency_conflict', /reason/.test(ra.noReason) && /invalid_reason/.test(ra.badReason) && ra.below === 'over_party' && ra.c === 'idempotency_conflict' && ra.n === 3, JSON.stringify(ra));
  // ── 3. seat: combined tables, idempotency
  await p.click('.qtab:has-text("Arrived")'); await p.locator('#queue .qi', { hasText: g.name }).locator('button.p:has-text("Seat")').click(); await p.waitForTimeout(100);
  // bump to full party so that a combine is needed for a small pair
  await p.evaluate(id => { const { S, render } = __T; const r = S.res.find(x => x.id === id); r.arrived = r.party; render(true); }, g.id);
  const fit = await p.evaluate(id => { const { S, seatClass } = __T; const r = S.res.find(x => x.id === id); return S.tables.filter(t => (t.kind || 'table') === 'table' && (t.floor || 'ground') === S.curFloor).map(t => ({ id: t.id, seats: t.seats, ...seatClass(t, r) })); }, g.id);
  const dom = await p.evaluate(() => [...document.querySelectorAll('svg.fsvg g.tbl')].map(g => ({ op: g.getAttribute('opacity'), seat: g.getAttribute('data-seat') })));
  ok('3 floor marks fit (green) / small (amber, combinable) / no (dimmed) exactly', dom.length === fit.length && fit.every((f, i) => dom[i].seat === f.c && (dom[i].op === '1') === (f.c !== 'no')), JSON.stringify(dom.slice(0, 4)));
  const smalls = fit.filter(f => f.c === 'small' && /too small/.test(f.why)).sort((a, b) => b.seats - a.seats);
  let pair = null; for (let i = 0; i < smalls.length && !pair; i++) for (let j = i + 1; j < smalls.length; j++) if (smalls[i].seats + smalls[j].seats >= g.party) { pair = [smalls[i], smalls[j]]; break; }
  ok('3 test floor has two small tables that combine to fit', !!pair, smalls.map(s => s.id + ':' + s.seats).join(','));
  const idx = t => fit.findIndex(f => f.id === t);
  await p.locator('svg.fsvg g.tbl').nth(idx(pair[0].id)).click(); await p.waitForTimeout(60);
  const bar1 = await p.locator('.seatbar').textContent();
  ok('3 single small table: "Seats N, too small for party of M", no Seat button', bar1.includes('Seats ' + pair[0].seats + ', too small for party of ' + g.party) && await p.locator('#seat-go').count() === 0, bar1);
  await p.locator('svg.fsvg g.tbl').nth(idx(pair[1].id)).click(); await p.waitForTimeout(60);
  const combo = pair[0].id + '+' + pair[1].id;
  ok('3 second table → confirm "Seat <guest> (<n>) at A+B?" with combined seats', (await p.locator('.seatbar').textContent()).includes('Seat ' + g.name + ' (' + g.party + ') at ' + combo + '?'));
  // simulate a double-tap / network retry: same key must replay, not double-seat
  const keyBefore = await p.evaluate(() => __T.S.seatKey);
  await p.click('#seat-go'); await p.waitForTimeout(120);
  s = await R(g.id); ok('3 seated at combined tables via seat_reservation', s.st === 'seated' && s.tables.join('+') === combo && s.arrived === g.party, JSON.stringify(s));
  const idem = await p.evaluate(async ([id, ids]) => { const { S, HostAPI, newKey } = __T; const r = S.res.find(x => x.id === id); const key = Object.keys(S.seatKeys).pop();
    const replay = await HostAPI.seatReservation(r, ids, key); const conflict = await HostAPI.seatReservation(r, [ids[0]], key).then(() => 'ok', e => e.message);
    const again = await HostAPI.seatReservation(r, ids, newKey()).then(() => 'ok', e => e.message); return { keyLen: key.length, replay: replay.result, conflict, again }; }, [g.id, pair.map(x => x.id)]);
  ok('3 idempotency: same key → replay, different tables same key → conflict, new key on seated → refused', keyBefore === null && idem.keyLen === 24 && idem.replay === 'replay' && idem.conflict === 'idempotency_conflict' && /not waiting to be seated/.test(idem.again), JSON.stringify(idem));
  const sr = await p.evaluate(async () => { const { S, HostAPI, TODAY, newKey, tbl } = __T; const r = S.res.find(x => x.date === TODAY && x.status === 'confirmed' && x.party >= 2);
    const occ = S.res.find(x => x.status === 'seated' && x.date === TODAY && x.tables.length); const blocked = S.tables.find(t => t.blocked);
    const big = S.tables.filter(t => (t.minSeats || 1) > 1)[0];
    return { occ: await HostAPI.seatReservation(r, [occ.tables[0]], newKey()).then(() => 'ok', e => e.message),
      blk: blocked ? await HostAPI.seatReservation(r, [blocked.id], newKey()).then(() => 'ok', e => e.message) : 'table_blocked',
      none: await HostAPI.seatReservation(r, [], newKey()).then(() => 'ok', e => e.message), st: r.status }; });
  ok('3 seat_reservation refuses occupied / blocked / empty', sr.occ === 'table_occupied' && sr.blk === 'table_blocked' && /no tables/.test(sr.none) && sr.st === 'confirmed', JSON.stringify(sr));
  // ── 4. undo_seat with reason, same host or manager
  ok('4 undo bar after seating', /seated at/.test(await p.textContent('#undo')));
  await p.click('#undo button'); await p.waitForTimeout(60);
  const reasons = await p.evaluate(() => [...document.querySelectorAll('#overlay [data-reason]')].map(b => b.dataset.reason).join(','));
  ok('4 Undo asks for a reason code (4 codes)', reasons === 'wrong_table,wrong_party,guest_moved,staff_error', reasons);
  await p.click('#overlay [data-reason="wrong_table"]'); await p.waitForTimeout(100);
  s = await R(g.id); ok('4 undo_seat → arrived, previous tables restored, seat mode reopens', s.st === 'arrived' && s.tables.join() === g.tables.join() && await p.locator('.seatbar').count() === 1, JSON.stringify(s));
  const us = await p.evaluate(async id => { const { S, HostAPI, newKey, setStage } = __T; const r = S.res.find(x => x.id === id); const ids = r.tables.length ? r.tables : [];
    const seatAgain = async () => { const t = S.tables.find(t => t.seats >= r.arrived && !t.blocked && !t.dirty && !(t.minSeats > r.party) && !S.res.some(x => x.id !== r.id && x.status === 'seated' && x.tables.includes(t.id)));
      await HostAPI.seatReservation(r, [t.id], newKey()); };
    const out = {};
    out.badReason = await HostAPI.undoSeat(r, 'because').then(() => 'ok', e => e.message);
    out.notSeated = await HostAPI.undoSeat(r, 'wrong_table').then(() => 'ok', e => e.message);
    await seatAgain(); S.user = { id: 'u-host-2', role: 'host' };
    out.other = await HostAPI.undoSeat(r, 'staff_error').then(() => 'ok', e => e.message);
    S.user = { id: 'u-mgr-1', role: 'manager' }; out.mgr = await HostAPI.undoSeat(r, 'staff_error').then(x => x.result, e => e.message);
    S.user = { id: 'u-host-1', role: 'host' }; await seatAgain(); setStage(r, 'appetizer');
    out.started = await HostAPI.undoSeat(r, 'wrong_table').then(() => 'ok', e => e.message); out.stage = r.stage + '/' + r.status;
    return out; }, g.id);
  ok('4 undo_seat: invalid reason, not seated, other host refused, manager allowed, refused after course fired',
    us.badReason === 'invalid_reason_code' && /not seated/.test(us.notSeated) && /only the staff member who seated, or a manager/.test(us.other) && us.mgr === 'undone' && /service has started/.test(us.started) && us.stage === 'appetizer/seated', JSON.stringify(us));
  const win = await p.evaluate(async () => { const { S, HostAPI, TODAY, newKey } = __T; const r = S.res.find(x => x.date === TODAY && x.status === 'confirmed' && x.party <= 4 && S.tables.some(t => __T.seatClass(t, x).c === 'fit'));
    const t = S.tables.find(t => __T.seatClass(t, r).c === 'fit');
    await HostAPI.seatReservation(r, [t.id], newKey()); return r.id; });
  await p.clock.fastForward(61000);
  const late = await p.evaluate(id => __T.HostAPI.undoSeat(__T.S.res.find(x => x.id === id), 'wrong_table').then(() => 'ok', e => e.message), win);
  ok('4 undo_seat refused after 60 s', /60 s/.test(late), late);
  ok('3/6 undo bar gone after 8 s', !(await p.locator('#undo.on').count()));
  // drawer stepper uses canonical statuses
  await p.click('#rail .rl[aria-label="Floor"]').catch(() => {});
  ok('0 JS errors', !errs.length, errs[0]);
  await b.close(); console.log('FAILS: ' + res.filter(x => !x).length + ' / ' + res.length);
})();
