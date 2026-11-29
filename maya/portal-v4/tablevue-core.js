/*!
 * tablevue-core.js — shared TableVue domain rules (portal + iPad host).
 * Pure functions: no DOM, no globals except the exported TVCore namespace.
 * Times are minutes after midnight (local restaurant time); dates are 'YYYY-MM-DD'.
 * Reference: iPad host v10 (deposit model, services, pacing, visit flags), with the
 * product decisions of 25 Nov 2026 applied (see RULES section comments).
 */
(function (root, factory) {
  if (typeof module === 'object' && module.exports) module.exports = factory();
  else root.TVCore = factory();
})(typeof self !== 'undefined' ? self : this, function () {
  'use strict';

  var VERSION = '1.5.0';
  var DEP_MODELS = { none: 'No deposit', per_cover: 'Per cover', per_table: 'Per table', fixed_per_booking: 'Fixed per booking (events)' };
  /* Reservation statuses: canonical set agreed with the Architect (matches migrations 0002-0005). */
  var STATUSES = ['pending', 'booked', 'confirmed', 'arrived', 'seated', 'completed', 'no_show', 'cancelled'];
  /* Course stages live on table_sessions.stage while the reservation stays 'seated'. They are NOT reservation statuses. */
  var STAGES = ['appetizer', 'entree', 'dessert', 'check', 'paid'];
  var SEATED = ['seated'];
  var PENDING = ['pending', 'booked', 'confirmed', 'arrived'];
  var CLOSED = ['completed', 'cancelled', 'no_show'];       // finalised bookings
  /* Legacy spellings still sent by older host-app builds. Read-only: mapped to canonical, never emitted.
     Delete LEGACY and normStatus once both apps are migrated. */
  var LEGACY = { left: 'completed', noshow: 'no_show', 'no-show': 'no_show', appetizer: 'seated', entree: 'seated', dessert: 'seated', check: 'seated', paid: 'seated' };
  function normStatus(s) { return LEGACY.hasOwnProperty(s) ? LEGACY[s] : s; }
  /** One-off migration of a legacy record in place: canonical status, course stage moved to r.stage. Returns r. */
  function migrateStatus(r) {
    if (!r) return r;
    if (STAGES.indexOf(r.status) >= 0 && r.stage == null) r.stage = r.status;
    r.status = normStatus(r.status);
    if (r.status !== 'seated') r.stage = null;
    return r;
  }
  var TERMINAL_DEP = ['refunded', 'forfeited', 'waived', 'applied'];
  var SLOT = 30;                                            // pacing window, minutes

  function hhmm(m) { var h = Math.floor(m / 60) % 24; return (h < 10 ? '0' : '') + h + ':' + (m % 60 < 10 ? '0' : '') + (m % 60); }
  function isLive(r) { var s = normStatus(r.status); return s !== 'cancelled' && s !== 'no_show'; }
  function num(v, d) { v = +v; return isFinite(v) ? v : d; }

  /* ── dates ── */
  function dayIndex(iso) { var p = String(iso).split('-'); return Date.UTC(+p[0], +p[1] - 1, +p[2]) / 86400000; }
  /** Whole minutes from (nowDate, nowMin) until (date, start). Integer-exact: no float drift, DST-free. */
  function minutesUntil(date, start, nowDate, nowMin) {
    return (dayIndex(date) - dayIndex(nowDate)) * 1440 + (start - nowMin);
  }

  /* ── services & policy ── */
  function serviceAt(rest, start) {
    var s = rest.services || [];
    for (var i = 0; i < s.length; i++) if (start >= s[i].start && start < s[i].end) return s[i];
    return null;
  }
  /**
   * Effective deposit policy for a slot. A service override may change only
   * model / amount / minParty. Refund window, no-show rule and terms are ALWAYS
   * the restaurant's (product decision: overrides inherit refund rules and terms).
   */
  function policyFor(rest, start) {
    var base = rest.policy || { model: 'none', amount: 0, minParty: 1, refundHours: 0, forfeitNoShow: true };
    var svc = serviceAt(rest, start), o = svc && svc.dep;
    return {
      model: o ? o.model : base.model,
      amount: num(o ? o.amount : base.amount, 0),
      minParty: num(o ? o.minParty : base.minParty, 1),
      refundHours: num(base.refundHours, 0),
      forfeitNoShow: base.forfeitNoShow !== false,
      source: o ? 'service:' + svc.id : 'restaurant'
    };
  }
  function depositQuote(rest, start, party, tableCount) {
    var p = policyFor(rest, start);
    if (!DEP_MODELS[p.model] || p.model === 'none' || party < p.minParty) return 0;
    if (p.model === 'per_cover') return p.amount * party;
    if (p.model === 'per_table') return p.amount * Math.max(1, tableCount || 1);
    return p.amount;
  }

  /* ── deposit terms (versioned, per restaurant) ── */
  function currentTerms(rest) {
    var t = rest.terms || [];
    return t.length ? t[t.length - 1] : null;
  }
  function termsVersion(rest, v) {
    var t = rest.terms || [];
    for (var i = 0; i < t.length; i++) if (t[i].version === v) return t[i];
    return null;
  }
  /** Publishes a new immutable terms version. Returns the new record, or null if text is empty/unchanged. */
  function publishTerms(rest, text, at) {
    text = String(text || '').trim();
    var cur = currentTerms(rest);
    if (!text || (cur && cur.text === text)) return null;
    rest.terms = rest.terms || [];
    var rec = { version: (cur ? cur.version : 0) + 1, text: text, publishedAt: at || null };
    rest.terms.push(rec);
    return rec;
  }

  /* ── deposit record & status ── */
  /** New deposit record for a booking (null when no deposit is due). Requires accepted current terms. */
  function makeDeposit(rest, start, party, tableCount, opt) {
    opt = opt || {};
    var amount = depositQuote(rest, start, party, tableCount);
    if (!amount) return { ok: true, dep: null };
    var t = currentTerms(rest);
    if (!t) return { ok: false, error: 'This restaurant has no published deposit terms. Publish them in Settings first.' };
    if (!opt.termsAccepted) return { ok: false, error: 'The guest must accept deposit terms v' + t.version + ' before the booking is saved.' };
    return { ok: true, dep: { amount: amount, paid: num(opt.paid, 0), method: opt.method || null, termsVersion: t.version, termsAcceptedAt: opt.at || null, state: null } };
  }
  /** Derived status. state holds terminal outcomes; otherwise status follows paid vs amount. */
  function depositStatus(dep) {
    if (!dep) return 'none';
    if (dep.state && TERMINAL_DEP.indexOf(dep.state) >= 0) return dep.state;
    if (!dep.paid) return 'required';
    if (dep.paid < dep.amount) return 'topup_due';
    if (dep.paid > dep.amount) return 'refund_due';
    return 'collected';
  }
  function depositBalance(dep) { return dep ? dep.amount - (dep.paid || 0) : 0; } // >0 owed by guest, <0 owed to guest

  /**
   * Outcome of a cancellation for the deposit.
   * Product rule: a cancel EXACTLY at the refund window is a refund (>=).
   */
  function cancelOutcome(rest, r, nowDate, nowMin) {
    var dep = r.dep;
    var mins = minutesUntil(r.date, r.start, nowDate, nowMin);
    var windowMin = policyFor(rest, r.start).refundHours * 60;
    var inWindow = mins >= windowMin;
    if (!dep || !dep.paid || TERMINAL_DEP.indexOf(dep.state) >= 0) return { depState: dep ? dep.state || null : null, refund: 0, retained: 0, inWindow: inWindow, minutesBefore: mins };
    return inWindow
      ? { depState: 'refunded', refund: dep.paid, retained: 0, inWindow: true, minutesBefore: mins }
      : { depState: 'forfeited', refund: 0, retained: dep.paid, inWindow: false, minutesBefore: mins };
  }
  function noShowOutcome(rest, r) {
    var dep = r.dep;
    if (!dep || !dep.paid || TERMINAL_DEP.indexOf(dep.state) >= 0) return { depState: dep ? dep.state || null : null, refund: 0, retained: 0 };
    return policyFor(rest, r.start).forfeitNoShow
      ? { depState: 'forfeited', refund: 0, retained: dep.paid }
      : { depState: 'refunded', refund: dep.paid, retained: 0 };
  }

  /* ── lateness ── */
  function isLate(r, nowDate, nowMin, rules) {
    return r.date === nowDate && (r.status === 'booked' || r.status === 'confirmed') && nowMin > r.start + num(rules && rules.graceMin, 10);
  }

  /* ── tables, slots & pacing ── */
  function span(r, nowDate, nowMin) {
    var s = r.start, e = r.start + (r.dur || 90);
    if (SEATED.indexOf(normStatus(r.status)) >= 0) { if (r.seatedAt != null) s = Math.min(s, r.seatedAt); if (r.date === nowDate) e = Math.max(e, nowMin); }
    if (normStatus(r.status) === 'completed') { if (r.seatedAt != null) s = Math.min(s, r.seatedAt); e = r.leftAt != null ? r.leftAt : e; }
    return [s, e];
  }
  function slotOf(start) { return Math.floor(start / SLOT) * SLOT; }
  function slotKey(date, start) { return date + '|' + slotOf(start); }
  function slotClosed(rest, date, start) { return !!(rest.closed && rest.closed[slotKey(date, start)]); }
  function slotCovers(resList, restId, date, start, ignoreId) {
    var s0 = slotOf(start), t = 0;
    for (var i = 0; i < resList.length; i++) {
      var r = resList[i];
      if (r.restaurant === restId && r.date === date && isLive(r) && r.id !== ignoreId && r.start >= s0 && r.start < s0 + SLOT) t += r.party;
    }
    return t;
  }
  /** null when the slot accepts `party` more covers, else a human-readable reason. */
  function pacingCheck(rest, resList, date, start, party, ignoreId) {
    var svc = serviceAt(rest, start);
    if (!svc) return 'Outside service hours.';
    if (slotClosed(rest, date, start)) return 'That slot is closed.';
    var cov = slotCovers(resList, rest.id, date, start, ignoreId);
    if (cov + party > svc.cap) return 'Slot full: ' + cov + ' covers booked, cap ' + svc.cap + ' per ' + SLOT + ' min.';
    return null;
  }
  function tableConflict(rest, resList, tableId, date, start, dur, ignoreId, nowDate, nowMin) {
    var t = (rest.tables || []).filter(function (x) { return x.id === tableId; })[0];
    if (!t) return 'Unknown table';
    if (t.blocked) return 'Out of service';
    for (var i = 0; i < resList.length; i++) {
      var r = resList[i];
      if (r.restaurant !== rest.id || r.date !== date || !isLive(r) || r.id === ignoreId || r.tables.indexOf(tableId) < 0 || normStatus(r.status) === 'completed') continue;
      var sp = span(r, nowDate, nowMin);
      if (start < sp[1] && sp[0] < start + dur) return 'Booked ' + hhmm(r.start) + ' · ' + String(r.name).split(' ')[0];
    }
    return null;
  }

  /* ── transfer ── */
  function depositPlan(oldDep, newAmount) {
    var oldAmount = oldDep ? oldDep.amount : 0, paid = oldDep ? (oldDep.paid || 0) : 0;
    if (!oldDep && !newAmount) return { action: 'none', delta: 0 };
    if (!oldDep && newAmount) return { action: 'create', delta: newAmount };
    if (oldDep && TERMINAL_DEP.indexOf(oldDep.state) >= 0) return { action: 'none', delta: 0 };
    if (!newAmount) return paid ? { action: 'refund', delta: paid } : { action: 'drop', delta: 0 };
    if (newAmount > paid && paid > 0) return { action: 'topup', delta: newAmount - paid };
    if (newAmount < paid) return { action: 'refund', delta: paid - newAmount };
    return { action: newAmount === oldAmount ? 'none' : 'update', delta: newAmount - oldAmount };
  }
  /**
   * Validates moving booking r to (date, start) at the SAME restaurant, keeping `tableIds`
   * (the chosen table, default = current tables; never silently re-assigned).
   */
  function checkTransfer(rest, resList, r, date, start, tableIds, nowDate, nowMin) {
    if (r.restaurant !== rest.id) return { ok: false, error: 'Transfers must stay within the same restaurant.' };
    if (PENDING.indexOf(normStatus(r.status)) < 0 || normStatus(r.status) === 'arrived') return { ok: false, error: 'Only upcoming bookings can be transferred.' };
    if (!date || dayIndex(date) < dayIndex(nowDate)) return { ok: false, error: 'Choose a date from today onward.' };
    if (date === nowDate && start < nowMin - 15) return { ok: false, error: 'That time has already passed today.' };
    if (date === r.date && start === r.start && String(tableIds) === String(r.tables)) return { ok: false, error: 'Pick a different date, time or table.' };
    var pace = pacingCheck(rest, resList, date, start, r.party, r.id);
    if (pace) return { ok: false, error: pace };
    tableIds = (tableIds && tableIds.length) ? tableIds.slice() : r.tables.slice();
    if (!tableIds.length) return { ok: false, error: 'Choose a table.' };
    var seats = 0;
    for (var i = 0; i < tableIds.length; i++) {
      var why = tableConflict(rest, resList, tableIds[i], date, start, r.dur || 90, r.id, nowDate, nowMin);
      if (why) return { ok: false, error: tableIds[i] + ' is not free then (' + why + ').', table: tableIds[i] };
      seats += ((rest.tables || []).filter(function (x) { return x.id === tableIds[i]; })[0] || { seats: 0 }).seats;
    }
    if (seats < r.party) return { ok: false, error: tableIds.join('+') + ' seats ' + seats + ', too small for ' + r.party + '.' };
    var newAmount = depositQuote(rest, start, r.party, tableIds.length);
    var plan = depositPlan(r.dep, newAmount);
    if (plan.action === 'create' && !currentTerms(rest)) return { ok: false, error: 'The new slot needs a deposit but no deposit terms are published.' };
    return { ok: true, tables: tableIds, newAmount: newAmount, deposit: plan };
  }
  /** Applies a validated transfer. Returns a log line. Caller must have run checkTransfer. */
  function applyTransfer(rest, r, chk, date, start, opt) {
    opt = opt || {};
    var from = r.date + ' ' + hhmm(r.start);
    r.date = date; r.start = start; r.tables = chk.tables.slice();
    var p = chk.deposit;
    if (p.action === 'create') {
      var t = currentTerms(rest);
      r.dep = { amount: chk.newAmount, paid: 0, method: null, termsVersion: opt.termsAccepted ? t.version : null, termsAcceptedAt: opt.termsAccepted ? (opt.at || null) : null, state: null };
    } else if (p.action === 'drop') r.dep = null;
    else if (r.dep && p.action !== 'none') r.dep.amount = chk.newAmount;
    else if (r.dep && p.action === 'none' && TERMINAL_DEP.indexOf(r.dep.state) < 0) r.dep.amount = chk.newAmount;
    return 'Transferred from ' + from + ' to ' + date + ' ' + hhmm(start) + ' · ' + chk.tables.join('+') + (p.action !== 'none' ? ' · deposit ' + p.action + (p.delta ? ' SAR ' + p.delta : '') : '');
  }


  /* ── guest confirmation (QR link) ── */
  /** Only confirmed bookings may show or send the guest confirmation / QR link. */
  function confirmationAllowed(r) { return !!r && normStatus(r.status) === 'confirmed'; }
  /** Unguessable link token: 128 random bits, base32 (26 chars). Prototype only: production tokens are issued by the server. */
  function newToken(randomBytes) {
    var b = randomBytes(16), A = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789', out = '', bits = 0, val = 0;
    for (var i = 0; i < b.length; i++) { val = (val << 8) | b[i]; bits += 8; while (bits >= 5) { out += A[(val >>> (bits - 5)) & 31]; bits -= 5; } }
    if (bits > 0) out += A[(val << (5 - bits)) & 31];
    return out;
  }
  /** Link stays valid while the booking is live; cancelled / no-show revoke it. */
  function tokenRevoked(r) { var s = normStatus(r.status); return s === 'cancelled' || s === 'no_show'; }

  /** Pull the booking code out of a scanned link (".../r/CODE") or a typed code. Case-insensitive. */
  function codeFromText(text) {
    var t = String(text == null ? '' : text).trim(), m = t.match(/\/r\/([A-Za-z0-9_-]+)/);
    return (m ? m[1] : t).toUpperCase();
  }
  /**
   * Host-stand check-in by QR scan or typed code. Pure: returns what to do, the caller applies it.
   * Same outcomes as the iPad host app (lookupCode); also accepts the Ref (the iPad's Ref is its token). Today's booking wins.
   * result: 'arrive' (nobody in yet: ask how many) | 'partial' (some in: ask how many more; .arrived/.remaining) | 'already_arrived' | 'already_seated' | 'completed'
   *         | 'refused' (cancelled / no-show) | 'not_confirmed' | 'not_found'
   */
  /* ── Link / code expiry (owned here; server enforces the same rule) ──
     A token stops working: immediately on cancel / no-show (revoked), and LINK_GRACE_MIN after the booked slot ends.
     It stays valid after arrival until then. Grace is a proposal pending Umair's decision (default 6 h). */
  var LINK_GRACE_MIN = 360;
  function tokenExpiresAt(r, graceMin) {               // absolute minutes since epoch-day 0
    var g = graceMin == null ? LINK_GRACE_MIN : graceMin;
    return dayIndex(r.date) * 1440 + (r.start || 0) + (r.dur || 90) + g;
  }
  function tokenExpired(r, nowDate, nowMin, graceMin) {
    if (!r || !r.token || tokenRevoked(r)) return true;
    if (nowDate == null) return false;
    return dayIndex(nowDate) * 1440 + (nowMin || 0) >= tokenExpiresAt(r, graceMin);
  }

  /* ── Check-in brute-force limit (client side; server-side limiting is Karim's) ──
     After MAX failed lookups inside WINDOW the box locks for LOCK. Pure: callers keep the state object. */
  var CHECKIN_LIMIT = { max: 5, windowMs: 60000, lockMs: 30000 };
  function checkinGate(state, nowMs) {
    state = state || {};
    if (state.lockedUntil && nowMs < state.lockedUntil) return { locked: true, retryInSec: Math.ceil((state.lockedUntil - nowMs) / 1000) };
    return { locked: false, retryInSec: 0 };
  }
  function checkinRecord(state, ok, nowMs, lim) {
    lim = lim || CHECKIN_LIMIT; state = state || {};
    var fails = (state.fails || []).filter(function (t) { return nowMs - t < lim.windowMs; });
    var lockedUntil = state.lockedUntil && nowMs < state.lockedUntil ? state.lockedUntil : 0;
    if (ok) return { fails: fails, lockedUntil: lockedUntil };   // a success does not wipe recent failures
    fails.push(nowMs);
    if (fails.length >= lim.max) { lockedUntil = nowMs + lim.lockMs; fails = []; }
    return { fails: fails, lockedUntil: lockedUntil };
  }
  /** Audit row for every lookup. Never stores the full code: first 3 characters only. */
  function checkinAudit(o, nowMs, staff) {
    var c = (o && o.code) || '';
    return { at: nowMs, staff: staff || null, outcome: o ? o.result : 'not_found', bookingId: o && o.booking ? o.booking.id || null : null,
      codePrefix: c ? c.slice(0, 3) + '…' : '', codeLength: c.length };
  }

  /* ── Arrivals by count (server: record_arrival / check_in_by_token, migration 0007b partial arrivals) ──
     arrived_count 0..party_size. First arrival moves confirmed -> arrived; back to 0 moves arrived -> confirmed.
     A negative delta (undo) needs one of the server's reason codes. */
  var ARRIVAL_REASONS = ['host_error', 'guest_left', 'duplicate_scan', 'other'];
  function arrivedCount(r) {
    if (!r) return 0;
    if (r.arrived != null) return r.arrived;
    var s = normStatus(r.status);
    return (s === 'arrived' || s === 'completed' || SEATED.indexOf(s) >= 0) ? (r.party || 0) : 0;   // status_default: whole party
  }
  /** Pure: what record_arrival(delta, reason) would do. Caller applies {arrived, status} on ok. */
  function recordArrival(r, delta, reason) {
    var s = normStatus(r && r.status), n = arrivedCount(r), party = (r && r.party) || 0;
    if (!r || ['confirmed', 'arrived', 'seated'].indexOf(s) < 0) return { ok: false, result: 'not_checkin_status' };
    if (!delta || delta !== Math.floor(delta)) return { ok: false, result: 'invalid_delta' };
    if (delta < 0 && !reason) return { ok: false, result: 'reason_required' };
    if (reason != null && ARRIVAL_REASONS.indexOf(reason) < 0) return { ok: false, result: 'invalid_reason' };
    if (n + delta < 0 || n + delta > party) return { ok: false, result: 'over_party', arrived: n, remaining: party - n };
    var m = n + delta, st = s;
    if (m > 0 && s === 'confirmed') st = 'arrived'; else if (m === 0 && s === 'arrived') st = 'confirmed';
    return { ok: true, result: m >= party ? 'arrived' : 'partial', arrived: m, remaining: party - m, status: st };
  }
  function checkInByCode(resList, text, today, nowMin) {
    var code = codeFromText(text);
    if (!code) return { result: 'not_found', ok: false, code: code };
    // Token (from the QR link) or the short Ref printed on the guest page. Staff-side only, so the Ref need not be secret.
    // A booking whose token was revoked (cancelled / no-show) no longer matches either way.
    var hit = (resList || []).filter(function (r) { return r.token && (String(r.token).toUpperCase() === code || (r.ref && String(r.ref).toUpperCase() === code)); });
    hit.sort(function (a, b) { return (a.date === today ? 0 : 1) - (b.date === today ? 0 : 1); });
    var r = hit[0];
    if (!r) return { result: 'not_found', ok: false, code: code };
    if (nowMin != null && !tokenRevoked(r) && tokenExpired(r, today, nowMin)) return { result: 'expired', ok: false, booking: r, code: code };
    var s = normStatus(r.status), out = function (res, ok) { return { result: res, ok: ok, booking: r, code: code }; };
    var n = arrivedCount(r);
    if ((s === 'confirmed' || s === 'arrived') && n > 0 && n < (r.party || 0)) { var o = out('partial', true); o.arrived = n; o.remaining = r.party - n; return o; }
    if (s === 'confirmed' && n === 0) { var a = out('arrive', true); a.arrived = 0; a.remaining = r.party || 0; return a; }
    if (s === 'arrived') return out('already_arrived', true);
    if (SEATED.indexOf(s) >= 0) return out('already_seated', true);
    if (s === 'completed') return out('completed', true);
    if (s === 'cancelled' || s === 'no_show') return out('refused', false);
    return out('not_confirmed', false);
  }
  /* Guest page shows seated guests as "checked in"; every other status goes out canonical. */
  var GUEST_STATUS = { seated: 'arrived' };
  /**
   * Data for the guest confirmation page (shape of window.TV_RESERVATION). Contains only what the guest needs:
   * first name, never phone, email, notes or tags. Terms text is the version the guest ACCEPTED, not the latest.
   */
  function guestPayload(rest, r, opt) {
    opt = opt || {};
    if (opt.nowDate != null && tokenExpired(r, opt.nowDate, opt.nowMin)) return null;   // server answers 404 for an expired link
    var st = normStatus(r.status), dep = r.dep, accepted = dep && dep.termsVersion ? termsVersion(rest, dep.termsVersion) : null;
    var shown = accepted || (dep ? currentTerms(rest) : null);   // no deposit = no terms to accept, so none shown
    return {
      restaurant: { name: rest.name, address: rest.address || '', mapsQuery: rest.mapsQuery || '', phone: rest.phone || '' },
      reservation: { ref: r.ref || '', token: r.token || '', guestFirst: String(r.name || '').split(' ')[0], date: r.date, time: hhmm(r.start),
        duration: (r.dur || 90) + ' min', covers: r.party, status: SEATED.indexOf(st) >= 0 ? 'arrived' : (GUEST_STATUS[st] || st) },
      terms: shown ? { version: shown.version, text: shown.text, accepted: !!accepted, acceptedAt: dep && dep.termsAcceptedAt || null } : null,
      deposit: dep ? { amount: dep.amount, status: depositStatus(dep) } : null,
      linkBase: rest.linkBase || opt.linkBase || ''
    };
  }
  function mapsUrl(rest) { var q = rest.mapsQuery || rest.address; return q ? 'https://www.google.com/maps/search/?api=1&query=' + encodeURIComponent(q) : null; }
  function telUrl(phone) { var d = String(phone || '').replace(/[^\d+]/g, ''); return d.replace(/\D/g, '').length >= 7 ? 'tel:' + d : null; }

  /* ── visit pattern flags (per restaurant) ── */
  var DERIVED = ['Frequent guest', 'Frequent canceller', 'No-show risk'];
  function guestKey(r) {
    var d = String(r.phone || '').replace(/\D/g, '');
    return d.length >= 7 ? 'tel:' + d : 'name:' + String(r.name || '').trim().toLowerCase();
  }
  /**
   * Visit stats for one guest at one restaurant. Mirrors view guest_visit_stats (0004):
   * closed bookings only, rolling window (default 12 months = 365 days) up to and including nowDate.
   */
  function visitPattern(resList, restId, key, nowDate, windowDays) {
    var visits = 0, cancels = 0, noshows = 0, closed = 0;
    var hi = nowDate ? dayIndex(nowDate) : Infinity, lo = nowDate ? hi - (windowDays == null ? 365 : windowDays) : -Infinity;
    for (var i = 0; i < resList.length; i++) {
      var r = resList[i], st = normStatus(r.status);
      if (r.restaurant !== restId || guestKey(r) !== key) continue;
      if (CLOSED.indexOf(st) < 0) continue;                 // only closed bookings count
      var di = dayIndex(r.date); if (di < lo || di > hi) continue;
      closed++;
      if (st === 'completed') visits++;
      else if (st === 'cancelled') cancels++;
      else noshows++;
    }
    return { visits: visits, cancels: cancels, noshows: noshows, closed: closed, cancelRate: closed ? cancels / closed : 0 };
  }
  /**
   * Thresholds use >= at the limit (product decision). Keys mirror restaurants.settings.guest_flags
   * (0004): frequent_visits, cancel_count, cancel_rate_pct, min_bookings, no_show_count.
   */
  var DEFAULT_RULES = { graceMin: 10, frequentVisits: 5, cancelCount: 2, cancelRatePct: 30, minBookings: 3, noShowCount: 2 };
  function derivedFlags(p, rules) {
    rules = rules || {};
    var out = [];
    if (p.visits >= num(rules.frequentVisits, 5)) out.push('Frequent guest');
    var byCount = p.cancels >= num(rules.cancelCount, 2);
    var byRate = p.closed >= num(rules.minBookings, 3) && p.cancelRate * 100 >= num(rules.cancelRatePct, 30);
    if (byCount || byRate) out.push('Frequent canceller');
    if (p.noshows >= num(rules.noShowCount, 2)) out.push('No-show risk');
    return out;
  }
  function rulesToDb(r) { return { frequent_visits: r.frequentVisits, cancel_count: r.cancelCount, cancel_rate_pct: r.cancelRatePct, min_bookings: r.minBookings, no_show_count: r.noShowCount, grace_min: r.graceMin }; }
  function validateRules(rules) {
    var e = {};
    ['frequentVisits', 'cancelCount', 'noShowCount', 'minBookings'].forEach(function (k) { if (!(rules[k] >= 1 && rules[k] % 1 === 0)) e[k] = 'Whole number, 1 or more'; });
    if (!(rules.cancelRatePct >= 1 && rules.cancelRatePct <= 100)) e.cancelRatePct = 'Between 1 and 100';
    if (!(rules.graceMin >= 0 && rules.graceMin <= 120)) e.graceMin = 'Between 0 and 120';
    return e;
  }
  function validatePolicy(p) {
    var e = {};
    if (!DEP_MODELS[p.model]) e.model = 'Unknown model';
    if (p.model !== 'none' && !(p.amount > 0)) e.amount = 'Amount must be above 0';
    if (!(p.minParty >= 1 && p.minParty % 1 === 0)) e.minParty = 'Whole number, 1 or more';
    if (p.refundHours != null && !(p.refundHours >= 0 && p.refundHours <= 720)) e.refundHours = 'Between 0 and 720 hours';
    return e;
  }

  return {
    hhmm: hhmm, VERSION: VERSION, DEP_MODELS: DEP_MODELS, STATUSES: STATUSES, STAGES: STAGES, SEATED: SEATED, PENDING: PENDING, CLOSED: CLOSED, DERIVED: DERIVED, SLOT: SLOT,
    isLive: isLive, minutesUntil: minutesUntil,
    serviceAt: serviceAt, policyFor: policyFor, depositQuote: depositQuote,
    currentTerms: currentTerms, termsVersion: termsVersion, publishTerms: publishTerms,
    makeDeposit: makeDeposit, depositStatus: depositStatus, depositBalance: depositBalance,
    cancelOutcome: cancelOutcome, noShowOutcome: noShowOutcome, isLate: isLate,
    span: span, slotOf: slotOf, slotKey: slotKey, slotClosed: slotClosed, slotCovers: slotCovers, pacingCheck: pacingCheck, tableConflict: tableConflict,
    depositPlan: depositPlan, checkTransfer: checkTransfer, applyTransfer: applyTransfer,
    guestKey: guestKey, visitPattern: visitPattern, derivedFlags: derivedFlags, DEFAULT_RULES: DEFAULT_RULES, rulesToDb: rulesToDb, normStatus: normStatus, migrateStatus: migrateStatus, LINK_GRACE_MIN: LINK_GRACE_MIN, tokenExpiresAt: tokenExpiresAt, tokenExpired: tokenExpired, CHECKIN_LIMIT: CHECKIN_LIMIT, checkinGate: checkinGate, checkinRecord: checkinRecord, checkinAudit: checkinAudit,
    validateRules: validateRules, validatePolicy: validatePolicy,
    confirmationAllowed: confirmationAllowed, newToken: newToken, tokenRevoked: tokenRevoked, guestPayload: guestPayload, mapsUrl: mapsUrl, telUrl: telUrl, codeFromText: codeFromText, checkInByCode: checkInByCode,
    ARRIVAL_REASONS: ARRIVAL_REASONS, arrivedCount: arrivedCount, recordArrival: recordArrival
  };
});
