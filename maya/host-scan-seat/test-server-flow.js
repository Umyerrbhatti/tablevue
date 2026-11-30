// iPad host aligned to server RPCs (Umair 28 Nov 20:51Z): canonical statuses, partial arrivals,
// seat_reservation with idempotency key + combined tables, undo_seat with reason + same-host/manager.
const { chromium } = require('playwright'); const fs = require('fs'); const path = require('path');
const FILE = path.resolve(process.argv[2] || 'v2.html');
(async () => {
  const src = fs.readFileSync(FILE, 'utf8'); const k = src.lastIndexOf('})();\n</script>');
  const html = src.slice(0, k) + 'window.seatWalkin=seatWalkin;window.Rfn=R;window.cancelRes=cancelRes;window.advanceFn=advance;window.autoAssign=autoAssign;window.defDur=defDur;window.__T={openRes:openRes,S:S,tbl:tbl,seatClass:seatClass,HostAPI:HostAPI,TODAY:TODAY,render:render,setStage:setStage,newKey:newKey};\n' + src.slice(k);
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
  // ── 5. walk-ins through the same functions
  await p.evaluate(() => { const S = __T.S; S.user = { id: 'u-host-1', role: 'host' }; document.getElementById('undo').classList.remove('on'); });
  const spy = await p.evaluate(() => { const H = __T.HostAPI, calls = []; ['createWalkIn', 'recordArrival', 'seatReservation', 'checkInByToken'].forEach(k => { const f = H[k]; H[k] = function () { calls.push(k); return f.apply(H, arguments); }; }); window.__calls = calls; return true; });
  await p.click('#rail .rl[aria-label="Today"]').catch(() => {}); await p.waitForTimeout(60);
  await p.click('.qscan button:has-text("+ Walk-in")'); await p.waitForTimeout(60);
  await p.fill('#overlay input[placeholder="Optional"]', 'Walk Test'); await p.click('#overlay button:has-text("Seat now")'); await p.waitForTimeout(150);
  const wk = await p.evaluate(() => { const r = __T.S.res.filter(x => x.name === 'Walk Test').pop(); return r && { st: r.status, n: r.arrived, party: r.party, tables: r.tables.slice(), src: r.source, by: r.seatedBy, calls: window.__calls.slice() }; });
  ok('5 walk-in "Seat now" = createWalkIn → record_arrival(party) → seat_reservation', !!wk && spy && wk.calls.join() === 'createWalkIn,recordArrival,seatReservation' && wk.st === 'seated' && wk.n === wk.party && wk.tables.length > 0 && wk.by === 'u-host-1' && wk.src === 'Walk-in', JSON.stringify(wk));
  ok('5 walk-in gets the same undo bar', /Walk Test seated at/.test(await p.textContent('#undo')));
  await p.click('#undo button'); await p.click('#overlay [data-reason="wrong_table"]'); await p.waitForTimeout(100);
  const wu = await p.evaluate(() => { const r = __T.S.res.filter(x => x.name === 'Walk Test').pop(); return r.status + ':' + r.arrived; });
  ok('5 walk-in undo_seat → arrived, party still counted', wu === 'arrived:' + wk.party, wu);
  const wf = await p.evaluate(async () => { const { S, TODAY } = __T; const occ = S.res.find(x => x.status === 'seated' && x.date === TODAY && x.tables.length);
    window.__calls.length = 0; const r = await window.seatWalkin({ name: 'Walk Clash', phone: '', party: 2, notes: '' }, [occ.tables[0]]);
    const w = S.res.filter(x => x.name === 'Walk Clash').pop(); return { ret: r, st: w.status, n: w.arrived, seatFor: S.seatFor === w.id, calls: window.__calls.join() }; });
  ok('5 walk-in on an occupied table is refused by seat_reservation; stays Arrived in seat mode', wf.ret === null && wf.st === 'arrived' && wf.n === 2 && wf.seatFor && /seatReservation/.test(wf.calls), JSON.stringify(wf));
  const wl = await p.evaluate(async () => { const { S, tbl } = __T; S.seatFor = null; S.wait.push({ id: 'w-test', name: 'Wait Test', phone: '', party: 2, quote: 20, added: S.now, notes: '' });
    const ids = window.autoAssign(2, __T.TODAY, S.now, window.defDur(2));
    window.__calls.length = 0; await window.seatWalkin(S.wait[S.wait.length - 1], ids, function () { S.wait = S.wait.filter(x => x.id !== 'w-test'); });
    const r = S.res.filter(x => x.name === 'Wait Test').pop(); return { st: r && r.status, left: S.wait.some(x => x.id === 'w-test'), calls: window.__calls.join() }; });
  ok('5 waitlist seat uses the same path; leaves the waitlist only once seated', wl.st === 'seated' && !wl.left && wl.calls === 'createWalkIn,recordArrival,seatReservation', JSON.stringify(wl));
  const legacyWalk = /R\(TODAY,S\.now,w\.name,w\.phone,w\.party,ids,'seated'/.test(src);
  ok('5 no direct status write for walk-ins left in the build', !legacyWalk);
  // ── 6. drawer status stepper: every step, every status (Umair/Rami 30 Nov)
  await p.evaluate(() => { const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); __T.S.seatFor = null; const H = __T.HostAPI; window.__rpc = [];
    ['confirmBooking', 'recordArrival', 'seatReservation', 'completeReservation', 'markNoShow', 'checkInByToken'].forEach(k => { const f = H['__' + k] || H[k]; H['__' + k] = f; H[k] = function () { window.__rpc.push(k); return f.apply(H, arguments); }; }); });
  const STEPS = ['booked', 'confirmed', 'arrived', 'seated', 'completed'], NEXT = { booked: 'confirmed', confirmed: 'arrived', arrived: 'seated', seated: 'completed' };
  const mk = st => p.evaluate(st => { const { S, TODAY } = __T; const r = window.Rfn(TODAY, S.now + 30, 'Step ' + st + ' ' + S.res.length, '', 2, [], 'confirmed', {}); r.status = st; r.arrived = (st === 'arrived' || st === 'seated' || st === 'completed') ? r.party : 0; r.stage = null; r.request = ''; window.__rpc.length = 0;
    __T.openRes(r.id); return r.id; }, st);
  const stepState = () => p.evaluate(() => [...document.querySelectorAll('#drawer [data-step]')].map(b => b.dataset.step + ':' + (b.disabled ? 'off' : 'on')).join(','));
  let stepperOk = true, details = [];
  for (const st of ['booked', 'confirmed', 'arrived', 'seated', 'completed']) {
    const id = await mk(st); await p.waitForTimeout(40);
    const state = await stepState(), want = STEPS.map(s => s + ':' + (NEXT[st] === s ? 'on' : 'off')).join(',');
    if (state !== want) { stepperOk = false; details.push(st + ' got ' + state); }
    // press every disabled step: nothing may change and no RPC may run
    for (const s of STEPS) { if (NEXT[st] === s) continue;
      const after = await p.evaluate(([id, s]) => { const b = document.querySelector('#drawer [data-step="' + s + '"]'); if (b) b.click(); const r = __T.S.res.find(x => x.id === id); return r.status + '|' + window.__rpc.length; }, [id, s]);
      if (after !== st + '|0') { stepperOk = false; details.push(st + ' pressed ' + s + ' → ' + after); } }
  }
  ok('6 stepper: only the next state is enabled from every status; pressing any other step changes nothing and calls no server function', stepperOk, details.join(' ; '));
  // the enabled step goes through the server flow
  let id = await mk('booked'); await p.click('#drawer [data-step="confirmed"]'); await p.waitForTimeout(40);
  ok('6 booked → Confirmed via confirmBooking', await p.evaluate(id => __T.S.res.find(x => x.id === id).status, id) === 'confirmed' && (await p.evaluate(() => window.__rpc.join())) === 'confirmBooking');
  id = await mk('confirmed'); await p.click('#drawer [data-step="arrived"]'); await p.waitForTimeout(60);
  ok('6 confirmed → Arrived opens the arrival sheet (no status write until a count is recorded)', await p.isVisible('#gs-arrive') && await p.evaluate(id => __T.S.res.find(x => x.id === id).status, id) === 'confirmed');
  await p.click('#gs-arrive'); await p.waitForTimeout(60);
  ok('6 … then record_arrival sets arrived with a count', await p.evaluate(id => { const r = __T.S.res.find(x => x.id === id); return r.status === 'arrived' && r.arrived === r.party; }, id) && (await p.evaluate(() => window.__rpc.join())).includes('recordArrival'));
  await p.evaluate(() => { __T.S.seatFor = null; document.getElementById('undo').classList.remove('on'); });
  id = await mk('arrived'); await p.click('#drawer [data-step="seated"]'); await p.waitForTimeout(60);
  ok('6 arrived → Seated opens seat mode (seat_reservation), no status write yet', await p.evaluate(id => __T.S.seatFor === id && __T.S.res.find(x => x.id === id).status === 'arrived', id));
  await p.evaluate(() => { __T.S.seatFor = null; });
  id = await p.evaluate(() => { const { S, TODAY } = __T; const r = window.Rfn(TODAY, S.now + 30, 'Flag Step', '', 2, [], 'confirmed', {}); r.status = 'arrived'; r.arrived = r.party; r.request = 'Severe peanut allergy'; r.reqResolution = null; __T.openRes(r.id); return r.id; });
  await p.click('#drawer [data-step="seated"]'); await p.waitForTimeout(60);
  ok('6 604a079 gate kept: a flagged booking asks Move / Not an allergy before seat mode', await p.isVisible('#rf-move') && await p.evaluate(() => !__T.S.seatFor));
  await p.evaluate(() => { const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); });
  id = await mk('seated'); await p.click('#drawer [data-step="completed"]'); await p.waitForTimeout(60);
  ok('6 seated → Completed via completeReservation', await p.evaluate(id => __T.S.res.find(x => x.id === id).status, id) === 'completed' && (await p.evaluate(() => window.__rpc.join())) === 'completeReservation');
  const rules = await p.evaluate(async () => { const { S, TODAY, HostAPI } = __T; const pick = () => window.Rfn(TODAY, S.now + 30, 'Rule ' + S.res.length, '', 2, [], 'confirmed', {});
    const a = pick(); a.status = 'seated'; a.arrived = 0; const c0 = await HostAPI.completeReservation(a).then(() => 'ok', e => e.message);
    const b = pick(); b.status = 'confirmed'; b.arrived = 2; const n2 = await HostAPI.markNoShow(b).then(() => 'ok', e => e.message);
    const c = pick(); c.status = 'arrived'; c.arrived = c.party; const cA = await HostAPI.completeReservation(c).then(() => 'ok', e => e.message);
    const d = pick(); d.status = 'confirmed'; d.arrived = 0; window.cancelRes(d, 'no_show', ''); await new Promise(r => setTimeout(r, 20));
    return { c0, n2, cA, d: d.status }; });
  ok('6 server rules: complete needs arrivals, no-show needs none, complete only from seated; no-show goes through markNoShow',
    /no arrivals recorded/.test(rules.c0) && /guests have arrived/.test(rules.n2) && /only a seated/.test(rules.cA) && rules.d === 'no_show', JSON.stringify(rules));
  await p.evaluate(() => { const S = __T.S; const r = window.Rfn(__T.TODAY, S.now + 30, 'Adv Step', '', 2, [], 'confirmed', {}); window.__adv = r.id; window.__rpc.length = 0; window.advanceFn(r); });
  await p.waitForTimeout(60);
  ok('6 primary button (advance) on a confirmed booking also goes to the arrival sheet', await p.isVisible('#gs-arrive') && await p.evaluate(() => __T.S.res.find(x => x.id === window.__adv).status) === 'confirmed');
  await p.evaluate(() => { const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); });
  // drawer stepper uses canonical statuses
  await p.click('#rail .rl[aria-label="Floor"]').catch(() => {});
  ok('0 JS errors', !errs.length, errs[0]);
  await b.close(); console.log('FAILS: ' + res.filter(x => !x).length + ' / ' + res.length);
})();
