const assert = require('assert');
const C = require('./tablevue-core.js');
let pass = 0, fail = 0;
function t(name, fn) { try { fn(); pass++; console.log('PASS', name); } catch (e) { fail++; console.log('FAIL', name, '—', e.message); } }

const T = (id, seats) => ({ id, seats, blocked: false });
function rest(o) {
  return Object.assign({
    id: 'r1', policy: { model: 'per_cover', amount: 150, minParty: 4, refundHours: 48, forfeitNoShow: true },
    terms: [{ version: 1, text: 'Deposit terms v1', publishedAt: 0 }],
    services: [{ id: 'lunch', start: 720, end: 930, step: 15, cap: 30 }, { id: 'dinner', start: 1080, end: 1410, step: 15, cap: 20, dep: { model: 'per_table', amount: 250, minParty: 6 } }],
    tables: [T('T1', 2), T('T2', 4), T('T3', 8), T('T4', 8)], closed: {}
  }, o || {});
}
const R = (o) => Object.assign({ id: 'x' + Math.random(), restaurant: 'r1', date: '2026-11-26', start: 1140, dur: 90, name: 'G', phone: '', party: 2, tables: ['T1'], status: 'confirmed', dep: null }, o);
const NOW_D = '2026-11-25', NOW_M = 20 * 60 + 15;

/* deposit quote & policy inheritance */
t('quote: per cover at lunch', () => assert.strictEqual(C.depositQuote(rest(), 750, 4, 1), 600));
t('quote: under minParty = 0', () => assert.strictEqual(C.depositQuote(rest(), 750, 3, 1), 0));
t('quote: dinner override per table', () => assert.strictEqual(C.depositQuote(rest(), 1140, 6, 2), 500));
t('quote: dinner override minParty 6', () => assert.strictEqual(C.depositQuote(rest(), 1140, 5, 1), 0));
t('quote: fixed per booking', () => { const r = rest(); r.policy.model = 'fixed_per_booking'; r.policy.amount = 1000; assert.strictEqual(C.depositQuote(r, 750, 4, 3), 1000); });
t('quote: model none = 0', () => { const r = rest(); r.policy.model = 'none'; assert.strictEqual(C.depositQuote(r, 750, 10, 1), 0); });
t('override inherits refundHours + forfeit from restaurant', () => { const p = C.policyFor(rest(), 1140); assert.strictEqual(p.refundHours, 48); assert.strictEqual(p.forfeitNoShow, true); assert.strictEqual(p.model, 'per_table'); });
t('override cannot change refundHours even if set', () => { const r = rest(); r.services[1].dep.refundHours = 1; assert.strictEqual(C.policyFor(r, 1140).refundHours, 48); });

/* terms */
t('terms: publish creates v2, keeps v1', () => { const r = rest(); const v = C.publishTerms(r, 'New wording', 5); assert.strictEqual(v.version, 2); assert.strictEqual(C.termsVersion(r, 1).text, 'Deposit terms v1'); });
t('terms: unchanged text does not bump', () => { const r = rest(); assert.strictEqual(C.publishTerms(r, 'Deposit terms v1'), null); assert.strictEqual(C.currentTerms(r).version, 1); });
t('terms: empty text rejected', () => assert.strictEqual(C.publishTerms(rest(), '   '), null));
t('makeDeposit: requires acceptance', () => assert.strictEqual(C.makeDeposit(rest(), 750, 4, 1, {}).ok, false));
t('makeDeposit: stores accepted version', () => { const m = C.makeDeposit(rest(), 750, 4, 1, { termsAccepted: true }); assert.ok(m.ok); assert.strictEqual(m.dep.termsVersion, 1); assert.strictEqual(m.dep.amount, 600); });
t('makeDeposit: no terms published -> blocked', () => assert.strictEqual(C.makeDeposit(rest({ terms: [] }), 750, 4, 1, { termsAccepted: true }).ok, false));
t('makeDeposit: no deposit due -> ok, null', () => { const m = C.makeDeposit(rest(), 750, 2, 1, {}); assert.ok(m.ok); assert.strictEqual(m.dep, null); });
t('booking keeps accepted version after terms change', () => { const r = rest(); const m = C.makeDeposit(r, 750, 4, 1, { termsAccepted: true }); C.publishTerms(r, 'v2 text'); assert.strictEqual(m.dep.termsVersion, 1); });

/* deposit status */
t('status: required/collected/topup/refund_due', () => {
  assert.strictEqual(C.depositStatus({ amount: 500, paid: 0 }), 'required');
  assert.strictEqual(C.depositStatus({ amount: 500, paid: 500 }), 'collected');
  assert.strictEqual(C.depositStatus({ amount: 750, paid: 500 }), 'topup_due');
  assert.strictEqual(C.depositStatus({ amount: 250, paid: 500 }), 'refund_due');
  assert.strictEqual(C.depositStatus({ amount: 500, paid: 500, state: 'forfeited' }), 'forfeited');
});

/* refund window boundary */
const at = (hoursBefore) => { const total = 2 * 1440 + 1200 - Math.round(hoursBefore * 60); return { d: total >= 1440 * 2 ? '2026-11-27' : total >= 1440 ? '2026-11-26' : '2026-11-25', m: ((total % 1440) + 1440) % 1440 }; };
const booking = () => R({ date: '2026-11-27', start: 1200, party: 4, dep: { amount: 600, paid: 600 } });
t('cancel exactly 48h before = REFUND', () => { const n = at(48); const o = C.cancelOutcome(rest(), booking(), n.d, n.m); assert.strictEqual(o.minutesBefore, 2880); assert.strictEqual(o.depState, 'refunded'); assert.strictEqual(o.refund, 600); });
t('cancel 47h59m before = FORFEIT', () => { const n = at(48 - 1 / 60); const o = C.cancelOutcome(rest(), booking(), n.d, n.m); assert.strictEqual(o.minutesBefore, 2879); assert.strictEqual(o.depState, 'forfeited'); });
t('cancel 48h01m before = REFUND', () => { const n = at(48 + 1 / 60); assert.strictEqual(C.cancelOutcome(rest(), booking(), n.d, n.m).depState, 'refunded'); });
t('cancel with nothing paid: no deposit movement', () => { const b = booking(); b.dep.paid = 0; assert.strictEqual(C.cancelOutcome(rest(), b, NOW_D, NOW_M).refund, 0); });
t('cancel refund window 0h: refund until start', () => { const r = rest(); r.policy.refundHours = 0; assert.strictEqual(C.cancelOutcome(r, booking(), '2026-11-27', 1200).depState, 'refunded'); });
t('no-show forfeits by default, refunds if policy says so', () => { assert.strictEqual(C.noShowOutcome(rest(), booking()).depState, 'forfeited'); const r = rest(); r.policy.forfeitNoShow = false; assert.strictEqual(C.noShowOutcome(r, booking()).depState, 'refunded'); });
t('minutesUntil across month boundary', () => assert.strictEqual(C.minutesUntil('2026-12-01', 60, '2026-11-30', 1380), 120));

/* late */
t('late: at grace = not late, grace+1 = late', () => { const r = R({ date: NOW_D, start: 1200 }); assert.strictEqual(C.isLate(r, NOW_D, 1210, { graceMin: 10 }), false); assert.strictEqual(C.isLate(r, NOW_D, 1211, { graceMin: 10 }), true); });
t('late: arrived never late', () => assert.strictEqual(C.isLate(R({ date: NOW_D, start: 1000, status: 'arrived' }), NOW_D, 1300, { graceMin: 10 }), false));

/* pacing */
t('pacing: closed slot blocked', () => { const r = rest(); r.closed[C.slotKey('2026-11-26', 1200)] = true; assert.match(C.pacingCheck(r, [], '2026-11-26', 1215, 2), /closed/); });
t('pacing: cap reached exactly allowed, +1 blocked', () => {
  const list = [R({ start: 1200, party: 18 })];
  assert.strictEqual(C.pacingCheck(rest(), list, '2026-11-26', 1210, 2), null);
  assert.match(C.pacingCheck(rest(), list, '2026-11-26', 1210, 3), /Slot full/);
});
t('pacing: other restaurant not counted', () => assert.strictEqual(C.pacingCheck(rest(), [R({ start: 1200, party: 20, restaurant: 'r2' })], '2026-11-26', 1200, 2), null));
t('pacing: outside service hours', () => assert.match(C.pacingCheck(rest(), [], '2026-11-26', 1000, 2), /Outside/));

/* transfer */
t('transfer: keeps chosen table', () => {
  const b = R({ id: 'b', tables: ['T2'], party: 2 });
  const c = C.checkTransfer(rest(), [b], b, '2026-11-27', 1140, ['T2'], NOW_D, NOW_M);
  assert.ok(c.ok, c.error); assert.deepStrictEqual(c.tables, ['T2']);
});
t('transfer: default keeps current table (no auto-reassign)', () => {
  const b = R({ id: 'b', tables: ['T2'] }), other = R({ id: 'o', date: '2026-11-27', start: 1140, tables: ['T2'] });
  const c = C.checkTransfer(rest(), [b, other], b, '2026-11-27', 1140, null, NOW_D, NOW_M);
  assert.strictEqual(c.ok, false); assert.match(c.error, /T2 is not free/);
});
t('transfer: respects closed slot', () => { const r = rest(); r.closed[C.slotKey('2026-11-27', 1140)] = true; const b = R({ id: 'b' }); assert.match(C.checkTransfer(r, [b], b, '2026-11-27', 1140, ['T1'], NOW_D, NOW_M).error, /closed/); });
t('transfer: respects pacing cap', () => { const b = R({ id: 'b', party: 4, tables: ['T2'] }); const full = R({ id: 'f', date: '2026-11-27', start: 1140, party: 18, tables: ['T3'] }); assert.match(C.checkTransfer(rest(), [b, full], b, '2026-11-27', 1145, ['T2'], NOW_D, NOW_M).error, /Slot full/); });
t('transfer: own covers excluded from pacing', () => { const b = R({ id: 'b', date: '2026-11-27', start: 1140, party: 16, tables: ['T3', 'T4'] }), f = R({ id: 'f', date: '2026-11-27', start: 1140, party: 4, tables: ['T2'] }); b.party = 16; assert.ok(C.checkTransfer(rest(), [b, f], b, '2026-11-27', 1150, ['T3', 'T4'], NOW_D, NOW_M).ok); });
t('transfer: other restaurant refused', () => { const b = R({ id: 'b', restaurant: 'r2' }); assert.match(C.checkTransfer(rest(), [b], b, '2026-11-27', 1140, ['T1'], NOW_D, NOW_M).error, /same restaurant/); });
t('transfer: seated/arrived refused', () => { ['seated', 'arrived', 'completed', 'cancelled'].forEach(s => { const b = R({ id: 'b', status: s }); assert.strictEqual(C.checkTransfer(rest(), [b], b, '2026-11-27', 1140, ['T1'], NOW_D, NOW_M).ok, false); }); });
t('transfer: past date refused', () => { const b = R({ id: 'b' }); assert.match(C.checkTransfer(rest(), [b], b, '2026-11-24', 1140, ['T1'], NOW_D, NOW_M).error, /today onward/); });
t('transfer: table too small refused', () => { const b = R({ id: 'b', party: 4, tables: ['T2'] }); assert.match(C.checkTransfer(rest(), [b], b, '2026-11-27', 1140, ['T1'], NOW_D, NOW_M).error, /too small/); });
t('transfer: lunch->dinner deposit top-up', () => {
  const b = R({ id: 'b', start: 750, party: 6, tables: ['T3'], dep: { amount: 900, paid: 900, termsVersion: 1 } });
  const c = C.checkTransfer(rest(), [b], b, '2026-11-27', 1140, ['T3', 'T4'], NOW_D, NOW_M);
  assert.ok(c.ok, c.error); assert.strictEqual(c.newAmount, 500); assert.deepStrictEqual(c.deposit, { action: 'refund', delta: 400 });
  C.applyTransfer(rest(), b, c, '2026-11-27', 1140); assert.strictEqual(b.dep.amount, 500); assert.strictEqual(C.depositStatus(b.dep), 'refund_due');
});
t('transfer: dinner->lunch with bigger quote -> topup_due', () => {
  const b = R({ id: 'b', start: 1140, party: 6, tables: ['T3'], dep: { amount: 250, paid: 250, termsVersion: 1 } });
  const c = C.checkTransfer(rest(), [b], b, '2026-11-27', 750, ['T3'], NOW_D, NOW_M);
  assert.deepStrictEqual(c.deposit, { action: 'topup', delta: 650 }); C.applyTransfer(rest(), b, c, '2026-11-27', 750);
  assert.strictEqual(C.depositStatus(b.dep), 'topup_due'); assert.strictEqual(C.depositBalance(b.dep), 650);
});
t('transfer: no deposit -> deposit created (needs terms)', () => {
  const b = R({ id: 'b', start: 750, party: 2, tables: ['T3'] }); b.party = 6;
  const c = C.checkTransfer(rest(), [b], b, '2026-11-27', 1140, ['T3'], NOW_D, NOW_M); assert.strictEqual(c.deposit.action, 'create');
  assert.strictEqual(C.checkTransfer(rest({ terms: [] }), [b], b, '2026-11-27', 1140, ['T3'], NOW_D, NOW_M).ok, false);
});
t('transfer: unpaid deposit no longer due -> dropped', () => {
  const b = R({ id: 'b', start: 750, party: 4, tables: ['T2'], dep: { amount: 600, paid: 0 } });
  const c = C.checkTransfer(rest(), [b], b, '2026-11-27', 1140, ['T2'], NOW_D, NOW_M); assert.strictEqual(c.deposit.action, 'drop');
  C.applyTransfer(rest(), b, c, '2026-11-27', 1140); assert.strictEqual(b.dep, null);
});

/* flags */
const hist = (n, status, o) => Array.from({ length: n }, (_, i) => R(Object.assign({ id: status + i, date: '2026-10-0' + ((i % 9) + 1), status, name: 'Sara', phone: '+966 50 000 0001' }, o)));
const key = C.guestKey({ phone: '+966 50 000 0001' });
const rules = { frequentVisits: 5, cancelCount: 2, cancelRatePct: 30, minBookings: 3, noShowCount: 2, graceMin: 10 };
t('frequent guest: exactly at limit (>=)', () => assert.ok(C.derivedFlags(C.visitPattern(hist(5, 'completed'), 'r1', key), rules).includes('Frequent guest')));
t('frequent guest: one below = no flag', () => assert.ok(!C.derivedFlags(C.visitPattern(hist(4, 'completed'), 'r1', key), rules).includes('Frequent guest')));
t('frequent canceller: exactly at count limit (>=)', () => assert.ok(C.derivedFlags(C.visitPattern(hist(2, 'cancelled'), 'r1', key), rules).includes('Frequent canceller')));
t('frequent canceller: rate exactly 30% (>=)', () => {
  const r2 = Object.assign({}, rules, { cancelCount: 99 });
  const list = hist(7, 'completed').concat(hist(3, 'cancelled')); // 3/10 = 30%
  assert.ok(C.derivedFlags(C.visitPattern(list, 'r1', key), r2).includes('Frequent canceller'));
});
t('cancel rate counts CLOSED bookings only (future/pending ignored)', () => {
  const r2 = Object.assign({}, rules, { cancelCount: 99 });
  const list = hist(2, 'completed').concat(hist(1, 'cancelled')).concat(hist(10, 'confirmed', { date: '2026-12-01' })); // 1/3 = 33% closed
  const p = C.visitPattern(list, 'r1', key); assert.strictEqual(p.closed, 3); assert.ok(Math.abs(p.cancelRate - 1 / 3) < 1e-9);
  assert.ok(C.derivedFlags(p, r2).includes('Frequent canceller'));
});
t('cancel rate below min closed bookings = no rate flag', () => { const r2 = Object.assign({}, rules, { cancelCount: 99 }); assert.ok(!C.derivedFlags(C.visitPattern(hist(1, 'completed').concat(hist(1, 'cancelled')), 'r1', key), r2).includes('Frequent canceller')); });
t('no-show risk: exactly at limit', () => assert.ok(C.derivedFlags(C.visitPattern(hist(2, 'no_show'), 'r1', key), rules).includes('No-show risk')));
t('flags are per restaurant', () => assert.deepStrictEqual(C.derivedFlags(C.visitPattern(hist(5, 'no_show', { restaurant: 'r2' }), 'r1', key), rules), []));
t('same name, different phone = different guest', () => { const list = hist(2, 'no_show', { phone: '+966 55 999 9999' }); assert.deepStrictEqual(C.derivedFlags(C.visitPattern(list, 'r1', key), rules), []); });
t('12-month window: older than 365 days ignored', () => { const old = hist(2, 'no_show', { date: '2025-11-24' }); assert.deepStrictEqual(C.derivedFlags(C.visitPattern(old, 'r1', key, '2026-11-25'), rules), []); });
t('12-month window: exactly 365 days ago counted', () => { const edge = hist(2, 'no_show', { date: '2025-11-25' }); assert.ok(C.derivedFlags(C.visitPattern(edge, 'r1', key, '2026-11-25'), rules).includes('No-show risk')); });
t('future-dated closed rows excluded when nowDate given', () => assert.strictEqual(C.visitPattern(hist(3, 'cancelled', { date: '2026-12-02' }), 'r1', key, '2026-11-25').closed, 0));
t('DB status spellings accepted (completed / no_show)', () => { const p = C.visitPattern(hist(5, 'completed').concat(hist(2, 'no_show')), 'r1', key); assert.strictEqual(p.visits, 5); assert.strictEqual(p.noshows, 2); });
t('rulesToDb maps to guest_flags keys', () => assert.deepStrictEqual(Object.keys(C.rulesToDb(C.DEFAULT_RULES)).sort(), ['cancel_count','cancel_rate_pct','frequent_visits','grace_min','min_bookings','no_show_count']));
t('rules validation', () => { assert.deepStrictEqual(C.validateRules(rules), {}); assert.ok(C.validateRules(Object.assign({}, rules, { frequentVisits: 0, cancelRatePct: 150 })).frequentVisits); });
t('policy validation', () => { assert.deepStrictEqual(C.validatePolicy(rest().policy), {}); assert.ok(C.validatePolicy({ model: 'per_cover', amount: 0, minParty: 1, refundHours: 48 }).amount); });

/* guest confirmation */
const rb = n => require('crypto').randomBytes(n);
t('confirmation gated to confirmed only', () => { ['booked','arrived','seated','completed','cancelled','no_show'].forEach(s => assert.strictEqual(C.confirmationAllowed({ status: s }), false, s)); assert.ok(C.confirmationAllowed({ status: 'confirmed' })); });
t('token: 26 chars, 128-bit, unique', () => { const a = C.newToken(rb), b = C.newToken(rb); assert.strictEqual(a.length, 26); assert.match(a, /^[A-Z2-9]+$/); assert.notStrictEqual(a, b); });
t('token revoked on cancel / no-show only', () => { assert.ok(C.tokenRevoked({ status: 'cancelled' })); assert.ok(C.tokenRevoked({ status: 'no_show' })); assert.ok(!C.tokenRevoked({ status: 'arrived' })); });
t('payload: no phone / notes / tags, first name only', () => { const r = rest(); const b = R({ name: 'Walid Haddad', phone: '+966 50 1', notes: 'VIP secret', tags: ['VIP'], status: 'confirmed', token: 'TOK' }); const p = C.guestPayload(r, b); const js = JSON.stringify(p); assert.ok(!js.includes('+966 50 1') && !js.includes('secret') && !js.includes('VIP')); assert.strictEqual(p.reservation.guestFirst, 'Walid'); assert.strictEqual(p.reservation.time, '19:00'); });
t('payload: shows ACCEPTED terms version, not latest', () => { const r = rest(); C.publishTerms(r, 'v2 text'); const b = R({ status: 'confirmed', dep: { amount: 600, paid: 600, termsVersion: 1, termsAcceptedAt: '2026-11-20' } }); const p = C.guestPayload(r, b); assert.strictEqual(p.terms.version, 1); assert.strictEqual(p.terms.text, 'Deposit terms v1'); assert.strictEqual(p.terms.accepted, true); assert.strictEqual(p.deposit.status, 'collected'); });
t('payload: seated maps to arrived, completed stays completed', () => { assert.strictEqual(C.guestPayload(rest(), R({ status: 'seated', stage: 'entree' })).reservation.status, 'arrived'); assert.strictEqual(C.guestPayload(rest(), R({ status: 'completed' })).reservation.status, 'completed'); });
t('payload: no deposit -> no terms block', () => assert.strictEqual(C.guestPayload(rest(), R({ status: 'confirmed' })).terms, null));
t('maps + tel urls', () => { assert.strictEqual(C.mapsUrl({ mapsQuery: 'Kilo Jeddah, Jeddah' }), 'https://www.google.com/maps/search/?api=1&query=Kilo%20Jeddah%2C%20Jeddah'); assert.strictEqual(C.mapsUrl({}), null); assert.strictEqual(C.telUrl('+966 12 000 0000'), 'tel:+966120000000'); assert.strictEqual(C.telUrl('12'), null); });


/* ── check-in by code (parity with iPad lookupCode) ── */
{
  const TK = 'ABCDEFGHJKLMNPQRSTUVWXYZ23', mk = (o) => Object.assign({ token: TK, ref: 'TV7K2Q9M', status: 'confirmed', date: 'D0' }, o);
  const ci = (list, txt) => C.checkInByCode(list, txt, 'D0').result;
  t('checkin: confirmed -> arrive', () => assert.ok(ci([mk()], TK) === 'arrive'));
  t('checkin: link form + lower case', () => assert.ok(ci([mk()], ' https://tablevue.app/r/' + TK.toLowerCase() + ' ') === 'arrive'));
  t('checkin: typed Ref works', () => assert.ok(ci([mk()], 'tv7k2q9m') === 'arrive'));
  t('checkin: booked -> not_confirmed', () => assert.ok(ci([mk({ status: 'booked' })], TK) === 'not_confirmed'));
  t('checkin: arrived -> already_arrived', () => assert.ok(ci([mk({ status: 'arrived' })], TK) === 'already_arrived'));
  t('checkin: entree -> already_seated', () => assert.ok(ci([mk({ status: 'seated', stage: 'entree' })], TK) === 'already_seated'));
  t('checkin: completed -> completed', () => assert.ok(ci([mk({ status: 'completed' })], TK) === 'completed'));
  t('checkin: no_show -> refused', () => assert.ok(ci([mk({ status: 'no_show' })], TK) === 'refused'));
  t('checkin: revoked token, Ref no longer matches', () => assert.ok(ci([mk({ token: null, status: 'cancelled' })], 'TV7K2Q9M') === 'not_found'));
  t('checkin: empty / unknown -> not_found', () => assert.ok(ci([mk()], '') === 'not_found' && ci([mk()], 'ZZZ') === 'not_found'));
  t('checkin: today preferred over other day', () => assert.ok(C.checkInByCode([mk({ date: 'D1', id: 1 }), mk({ date: 'D0', id: 2 })], TK, 'D0').booking.id === 2));
}

/* ── arrivals by count (core 1.5.0, mirrors record_arrival) ── */
{
  const TK = 'ABCDEFGHJKLMNPQRSTUVWXYZ23', mk = (o) => Object.assign({ token: TK, status: 'confirmed', date: 'D0', party: 6 }, o);
  t('count: partial 2 of 6 -> partial, remaining 4', () => { const o = C.checkInByCode([mk({ status: 'arrived', arrived: 2 })], TK, 'D0'); assert.deepStrictEqual([o.result, o.arrived, o.remaining], ['partial', 2, 4]); });
  t('count: all in -> already_arrived', () => assert.strictEqual(C.checkInByCode([mk({ status: 'arrived', arrived: 6 })], TK, 'D0').result, 'already_arrived'));
  t('count: legacy arrived without count = whole party', () => assert.strictEqual(C.arrivedCount({ status: 'arrived', party: 4 }), 4));
  t('record: 2 of 6 on confirmed -> arrived status, partial', () => assert.deepStrictEqual((({ ok, result, arrived, status }) => [ok, result, arrived, status])(C.recordArrival(mk({ arrived: 0 }), 2)), [true, 'partial', 2, 'arrived']));
  t('record: rest arrives -> arrived', () => assert.strictEqual(C.recordArrival(mk({ status: 'arrived', arrived: 2 }), 4).result, 'arrived'));
  t('record: over party refused', () => assert.strictEqual(C.recordArrival(mk({ arrived: 5, status: 'arrived' }), 2).result, 'over_party'));
  t('record: undo needs reason', () => assert.strictEqual(C.recordArrival(mk({ arrived: 2, status: 'arrived' }), -2).result, 'reason_required'));
  t('record: undo reason must be a server code (host_undo refused)', () => assert.strictEqual(C.recordArrival(mk({ arrived: 2, status: 'arrived' }), -2, 'host_undo').result, 'invalid_reason'));
  t('record: undo to 0 -> confirmed', () => assert.strictEqual(C.recordArrival(mk({ arrived: 2, status: 'arrived' }), -2, 'host_error').status, 'confirmed'));
  t('record: booked refused', () => assert.strictEqual(C.recordArrival(mk({ status: 'booked' }), 1).result, 'not_checkin_status'));
  t('record: reason codes match server', () => assert.deepStrictEqual(C.ARRIVAL_REASONS, ['host_error', 'guest_left', 'duplicate_scan', 'other']));
}

/* ── canonical statuses (Architect, final) + legacy read-only mapping ── */
t('statuses: canonical set exactly', () => assert.deepStrictEqual(C.STATUSES, ['pending', 'booked', 'confirmed', 'arrived', 'seated', 'completed', 'no_show', 'cancelled']));
t('statuses: course stages are not statuses', () => C.STAGES.forEach(x => assert.ok(C.STATUSES.indexOf(x) < 0)));
t('normStatus: legacy -> canonical', () => { const m = { left: 'completed', noshow: 'no_show', 'no-show': 'no_show', entree: 'seated', paid: 'seated' }; Object.keys(m).forEach(k => assert.strictEqual(C.normStatus(k), m[k])); });
t('normStatus: never emits a legacy value', () => C.STATUSES.concat(['left', 'noshow', 'no-show'], C.STAGES).forEach(x => assert.ok(C.STATUSES.indexOf(C.normStatus(x)) >= 0, x)));
t('migrateStatus: course stage moves to r.stage', () => { const r = C.migrateStatus({ status: 'dessert' }); assert.deepStrictEqual([r.status, r.stage], ['seated', 'dessert']); });
t('migrateStatus: non-seated clears stage', () => { const r = C.migrateStatus({ status: 'left', stage: 'paid' }); assert.deepStrictEqual([r.status, r.stage], ['completed', null]); });
t('legacy input still read correctly (old host build)', () => { assert.strictEqual(C.isLive({ status: 'noshow' }), false); assert.strictEqual(C.checkInByCode([{ token: 'X1', status: 'left', date: 'd' }], 'X1', 'd').result, 'completed'); });
t('payload emits canonical only', () => ['booked', 'confirmed', 'arrived', 'completed', 'no_show', 'cancelled', 'noshow', 'left'].forEach(st => { const out = C.guestPayload(rest(), R({ status: st })).reservation.status; assert.ok(['left', 'noshow', 'no-show'].indexOf(out) < 0, st + '->' + out); }));

/* ── link expiry + check-in limiter + audit (core 1.4.0) ── */
{
  const B = (o) => Object.assign({ id: 'x', token: 'TOK123456', date: '2026-11-26', start: 20 * 60, dur: 90, status: 'confirmed' }, o);
  t('expiry: valid before slot end + 6h', () => assert.strictEqual(C.tokenExpired(B(), '2026-11-27', 3 * 60 + 29), false));   // 20:00+90m+6h = 03:30 next day
  t('expiry: expired exactly at slot end + 6h', () => assert.strictEqual(C.tokenExpired(B(), '2026-11-27', 3 * 60 + 30), true));
  t('expiry: still valid after arrival', () => assert.strictEqual(C.tokenExpired(B({ status: 'arrived' }), '2026-11-26', 23 * 60), false));
  t('expiry: cancel / no-show revoke immediately', () => { assert.ok(C.tokenExpired(B({ status: 'cancelled' }), '2026-11-26', 0)); assert.ok(C.tokenExpired(B({ status: 'no_show' }), '2026-11-26', 0)); });
  t('expiry: grace is configurable', () => assert.strictEqual(C.tokenExpired(B(), '2026-11-26', 21 * 60 + 31, 0), true));
  t('checkin: expired code -> expired (not arrive)', () => assert.strictEqual(C.checkInByCode([B({ date: '2026-11-25' })], 'TOK123456', '2026-11-26', 20 * 60).result, 'expired'));
  t('checkin: without a clock, no expiry applied (back-compat)', () => assert.strictEqual(C.checkInByCode([B({ date: '2026-11-25' })], 'TOK123456', '2026-11-26').result, 'arrive'));
  t('payload: expired link -> null (server 404)', () => assert.strictEqual(C.guestPayload(rest(), R({ token: 'T1', date: '2026-11-20' }), { nowDate: '2026-11-26', nowMin: 600 }), null));
  t('limiter: 4 fails in 60s = not locked', () => { let st = {}; for (let i = 0; i < 4; i++) st = C.checkinRecord(st, false, 1000 * i); assert.strictEqual(C.checkinGate(st, 5000).locked, false); });
  t('limiter: 5th fail locks for 30s', () => { let st = {}; for (let i = 0; i < 5; i++) st = C.checkinRecord(st, false, 1000 * i); const g = C.checkinGate(st, 4000); assert.ok(g.locked && g.retryInSec === 30); assert.strictEqual(C.checkinGate(st, 34001).locked, false); });
  t('limiter: fails older than 60s drop out', () => { let st = {}; for (let i = 0; i < 4; i++) st = C.checkinRecord(st, false, 0); st = C.checkinRecord(st, false, 61000); assert.strictEqual(C.checkinGate(st, 61000).locked, false); });
  t('limiter: a success does not reset the count', () => { let st = {}; for (let i = 0; i < 4; i++) st = C.checkinRecord(st, false, i); st = C.checkinRecord(st, true, 10); st = C.checkinRecord(st, false, 11); assert.ok(C.checkinGate(st, 12).locked); });
  t('audit: never stores the full code', () => { const a = C.checkinAudit({ result: 'arrive', code: 'ABCDEFGHJKLMNPQRSTUVWXYZ23', booking: { id: 'r9' } }, 5, 'host'); assert.deepStrictEqual([a.codePrefix, a.codeLength, a.bookingId, a.outcome], ['ABC…', 26, 'r9', 'arrive']); assert.ok(JSON.stringify(a).indexOf('ABCDEFG') < 0); });
}
console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
