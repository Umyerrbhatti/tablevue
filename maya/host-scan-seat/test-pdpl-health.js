// iPad host: PDPL review (approved 29 Nov) — optional per-seat allergies on the host booking form, relayed badge +
// "Confirmed" at the table, kitchen-only output, no health text on checks or in WhatsApp/email, consent version + lang.
const { chromium } = require('playwright'); const fs = require('fs'); const path = require('path');
const FILE = path.resolve(process.argv[2] || path.join(__dirname, 'ipad-host-full.html'));
(async () => {
  const src = fs.readFileSync(FILE, 'utf8'); const k = src.lastIndexOf('})();\n</script>');
  const html = src.slice(0, k) + 'window.startSeating=startSeating;window.openTableT=openTable;window.Rfn=R;window.MSG_TPL_T=MSG_TPL;window.MSG_ON=MESSAGING_ENABLED;window.kitchenTicket=kitchenTicket;window.reqFlagOpen=reqFlagOpen;window.__T={S:S,resForm:resForm,openRes:openRes,printCheck:printCheck,checkPayload:checkPayload,msgModal:msgModal,MSG_TEMPLATES:MSG_TEMPLATES,ALLERGY_RE:ALLERGY_RE,HostAPI:HostAPI,TODAY:TODAY,render:render,applyStatus:applyStatus,arrivalSheet:arrivalSheet};\n' + src.slice(k);
  const b = await chromium.launch(); const res = []; const ok = (n, c, d) => { res.push(c); console.log((c ? 'PASS ' : 'FAIL ') + n + (d && !c ? ' — ' + d : '')); };
  const p = await (await b.newContext({ viewport: { width: 1180, height: 820 } })).newPage(); const errs = [];
  p.on('pageerror', e => errs.push(e.message)); p.on('dialog', d => { errs.push('dialog'); d.dismiss(); });
  await p.clock.install({ time: new Date('2026-11-28T17:00:00Z') });
  await p.route(/fonts\./, r => r.abort()); await p.route('file://' + FILE, r => r.fulfill({ contentType: 'text/html', body: html }));
  await p.goto('file://' + FILE); await p.waitForTimeout(300);
  const newForm = async (name, party) => { await p.evaluate(([n, party]) => __T.resForm({ party: party }), [name, party]); await p.waitForTimeout(60);
    await p.fill('#overlay .fg input.in >> nth=0', name); };
  const save = async () => { await p.click('#overlay .mft .btn.p'); await p.waitForTimeout(80); };
  const byName = n => p.evaluate(n => { const r = __T.S.res.filter(x => x.name === n).pop(); return r ? { id: r.id, health: r.health || [], log: r.log.map(l => l.txt || l).join('|') } : null; }, n);
  // 1 optional
  await newForm('Plain Guest', 2); await save();
  const r1 = await byName('Plain Guest');
  ok('1 host form: allergy optional, booking saves with none', !!r1 && r1.health.length === 0, JSON.stringify(r1));
  // 2 per seat, relay notice, child + guardian, remember
  await newForm('Relay Guest', 4);
  ok('2 form has the per-seat section; Requests no longer asks for allergies', await p.locator('#health').count() === 1 && !/allergies,/i.test(await p.getAttribute('#overlay textarea[placeholder^="What the guest"]', 'placeholder')));
  await p.click('#h-add'); await p.fill('#health .hrow[data-seat="S1"] input[aria-label="Allergy or dietary need"]', 'Sesame');
  ok('2 remember shown for S1 and UNTICKED by default', await p.isVisible('#h-remember') && !(await p.isChecked('#h-remember')));
  await p.click('#h-add'); await p.fill('#health .hrow[data-seat="S2"] input[aria-label="Allergy or dietary need"]', 'Coeliac');
  await p.click('#h-add'); await p.locator('#health .hrow[data-seat="S3"] input[aria-label="Child"]').check(); await p.fill('#health .hrow[data-seat="S3"] input[aria-label="Allergy or dietary need"]', 'Milk');
  ok('2 relay notice shown with the agreed wording', /You confirm these guests agreed to share this with the restaurant/.test(await p.textContent('#health')) && await p.isVisible('#h-agree'));
  await save();
  ok('2 relayed entries without the caller\'s agreement are blocked', !(await byName('Relay Guest')) && /agreed/.test(await p.textContent('#overlay .ferr:not(:empty)')));
  await p.check('#h-agree'); await p.selectOption('#health .hrow[data-seat="S3"] select[aria-label="Guardian"]', ''); await save();
  ok('3 child without guardian is blocked', !(await byName('Relay Guest')));
  const gopts = await p.locator('#health .hrow[data-seat="S3"] select[aria-label="Guardian"] option').allTextContents();
  ok('3 guardian = caller or an adult seat', gopts.includes('Guardian: S1 (caller)') && gopts.includes('Guardian: S2'), gopts.join(','));
  await p.selectOption('#health .hrow[data-seat="S3"] select[aria-label="Guardian"]', '1'); await p.check('#h-remember'); await save();
  const r2 = await byName('Relay Guest');
  ok('4 saved per seat with server labels, relayed flag, guardian', !!r2 && r2.health.map(e => e.seat_label + ':' + e.relayed).join() === 'S1:false,S2:true,S3:true' && r2.health[2].is_minor === true && r2.health[0].is_minor === false && r2.health[2].guardian_seat === 'S1', JSON.stringify(r2 && r2.health));
  ok('4 consent wording version (placeholder) + language + source on each entry', !!r2 && r2.health.every(e => /PENDING_COUNSEL/.test(e.consent.wording_version) && e.consent.lang === 'en') && r2.health.map(e => e.consent.source).join() === 'self,booker_relay,guardian');
  const rem = await p.evaluate(() => (__T.S.guests['relay guest'] || {}).allergyProfileConsent);
  ok('5 remember ticked → separate profile consent for S1, versioned', !!rem && rem.seat === 'S1' && rem.purpose === 'health_data_allergy_profile' && /PENDING_COUNSEL/.test(rem.wording_version) && rem.source === 'phone' && rem.recorded_by === 'u-host-1' && rem.read_aloud === true);
  ok('4 booking log names seats only, never the allergy text', !!r2 && !/Sesame|Coeliac|Milk/.test(r2.log) && /S2 \(relayed\)/.test(r2.log), r2 && r2.log);
  // 3 host views: badge, confirm at table
  await p.evaluate(() => { const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); });
  await p.evaluate(id => __T.openRes(id), r2.id); await p.waitForTimeout(80);
  ok('6 drawer shows entries + "Relayed by booker – confirm at table" on S2 and S3 only', await p.locator('#drawer .hentry[data-seat="S2"] .relayed').count() === 1 && await p.locator('#drawer .hentry[data-seat="S3"] .relayed').count() === 1 && await p.locator('#drawer .hentry[data-seat="S1"] .relayed').count() === 0);
  ok('6 "Confirmed" not offered before the party is at the table', await p.locator('#drawer [data-confirm]').count() === 0);
  await p.evaluate(id => { const r = __T.S.res.find(x => x.id === id); r.arrived = r.party; __T.applyStatus(r, 'arrived'); __T.openRes(id); }, r2.id); await p.waitForTimeout(80);
  await p.click('#drawer [data-confirm="S2"]'); await p.waitForTimeout(60);
  const c2 = await p.evaluate(id => { const r = __T.S.res.find(x => x.id === id); return { e: r.health[1].confirmed, log: r.log[0].txt }; }, r2.id);
  ok('6 host "Confirmed" records who/when; badge gone for S2; log has seat only', !!c2.e && c2.e.by === 'u-host-1' && await p.locator('#drawer .hentry[data-seat="S2"] .relayed').count() === 0 && /S2 confirmed/.test(c2.log) && !/Coeliac/.test(c2.log), JSON.stringify(c2));
  // queue badge + arrival sheet
  const qb = await p.evaluate(id => { __T.S.qtab = 'arrived'; __T.S.view = 'today'; __T.render(true); const n = __T.S.res.find(x => x.id === id).name; const c = [...document.querySelectorAll('#queue .qi')].find(x => x.textContent.includes(n)); return c ? c.textContent : ''; }, r2.id);
  ok('6 queue card shows the relayed badge while any entry is unconfirmed', /Relayed by booker – confirm at table/.test(qb) && /3 allergy entries/.test(qb), qb.slice(0, 120));
  const sheet = await p.evaluate(() => { const { S, TODAY, arrivalSheet } = __T; const r = S.res.find(x => x.date === TODAY && x.status === 'confirmed' && (x.health || []).length); arrivalSheet(r, { desk: true }); const t = document.querySelector('#overlay .hcard'); const out = t ? t.textContent : ''; const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); return out; });
  ok('6 arrival sheet (scan) shows the seat entries + relayed badge for the seeded booking', /S3/.test(sheet) && /Relayed by booker – confirm at table/.test(sheet), sheet);
  await p.evaluate(id => __T.openRes(id), r2.id); await p.waitForTimeout(60);
  // 4 kitchen only
  await p.click('#drawer #kt-open'); await p.waitForTimeout(60);
  const kt = await p.textContent('#kitchenSlip');
  ok('7 kitchen ticket lists seats + notes, flags unconfirmed, no guest name', /Sesame/.test(kt) && /Coeliac/.test(kt) && /S3 \(child\)/.test(kt) && /RELAYED – UNCONFIRMED/.test(kt) && !kt.includes('Relay Guest'), kt);
  await p.click('#kt-send'); await p.waitForTimeout(60);
  const job = await p.evaluate(() => (__T.S.printJobs || []).slice(-1)[0]);
  ok('7 kitchen print job is notes_slip with payload {} (server reads notes)', !!job && job.kind === 'notes_slip' && JSON.stringify(job.payload) === '{}');
  const ck = await p.evaluate(id => { const r = __T.S.res.find(x => x.id === id); __T.printCheck(r); return JSON.stringify(__T.checkPayload(r)); }, r2.id); await p.waitForTimeout(80);
  const slipTxt = await p.textContent('#checkSlip');
  ok('8 check slip / guest receipt and its print payload carry no allergy text', !/Sesame|Coeliac|Milk|allerg/i.test(slipTxt + ck), slipTxt + ck);
  await p.evaluate(() => { const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); });
  // 5 messages
  const tpl = await p.evaluate(() => Object.values(__T.MSG_TEMPLATES).filter(t => __T.ALLERGY_RE.test(t) || /\{(request|notes|health)\}/.test(t)).length);
  ok('9 message templates contain no health text or health placeholders', tpl === 0);
  const shape = await p.evaluate(rid => { const r = __T.S.res.find(x => x.id === rid); __T.msgModal({ res: r.id, name: r.name, phone: '+966 55 000 0000', party: r.party, time: '8:00 PM' }, () => {});
    const ro = document.querySelector('#overlay textarea').readOnly; document.querySelector('#overlay .mft .btn.p').click(); const o = __T.S.msgOutbox || []; const q = o[o.length - 1];
    return { ro, q, keys: q ? Object.keys(q) : [] }; }, r2.id);
  ok('9 Tariq: request maps to queue_guest_message — reservation id + template key + allowlisted params; no text, no "to"; preview is read-only',
    shape.ro && shape.q && shape.q.p_reservation === r2.id && shape.q.p_template === 'booking_confirmed' && shape.q.p_channel === 'whatsapp' &&
    Object.keys(shape.q.p_params).every(k => ['guest_first_name', 'party_size', 'time', 'restaurant_name'].includes(k)) && !('text' in shape.q) && !('to' in shape.q) && shape.q.p_deposit === null, JSON.stringify(shape.q));
  const kc = await p.evaluate(() => { const T = window.MSG_TPL_T; const want = { booking_confirmed: 'guest_first_name,party_size,time,restaurant_name', running_late_check: 'guest_first_name,time,restaurant_name', reservation_link: 'guest_first_name,restaurant_name', feedback_request: 'guest_first_name,restaurant_name', table_ready: 'guest_first_name,restaurant_name', wait_update: 'guest_first_name,wait_minutes,restaurant_name' };
    return Object.values(T).filter(t => want[t.key] !== t.params.join(',')).map(t => t.key); });
  ok('9 template keys + params match Karim\'s 6 Dec contract exactly (no link param)', kc.length === 0, kc.join(','));
  ok('9 kill switch off: nothing sent; Karim contract flags p_client_health_hit / p_health_override false on a clean message', shape.q.sent === false && !('server_check' in shape.q) && shape.q.p_health_override === false && shape.q.p_client_health_hit === false && (await p.evaluate(() => window.MSG_ON)) === false);
  const hp = await p.evaluate(rid => { const got = []; __T.msgModal({ res: rid, name: 'Nut Allergy', phone: '+966 55 000 0000', party: 2, time: '8:00 PM' }, (k, t) => got.push(k));
    document.querySelector('#overlay .mft .btn.p').click(); const first = got.length, warned = /may contain allergy or health details/.test(document.getElementById('msg-health').textContent);
    document.getElementById('msg-anyway').click(); const o = __T.S.msgOutbox; const q = o[o.length - 1]; const rec = (__T.S.healthPrompts || []).slice(-1)[0];
    return { first, warned, sent: got.length, hit: q.p_client_health_hit, ovr: q.p_health_override, rec: rec && rec.action, by: rec && rec.by, recText: JSON.stringify(rec).includes('Allergy') }; }, r2.id);
  ok('9 params that look like health text → dismissible prompt; "send anyway" sets health_override + records who/when (no text); never a hard block',
    hp.first === 0 && hp.warned && hp.sent === 1 && hp.hit && hp.ovr && hp.rec === 'sent_anyway' && hp.by === 'u-host-1' && !hp.recText, JSON.stringify(hp));
  const wl = await p.evaluate(() => { const got = []; __T.msgModal({ name: 'Walk Waiter', phone: '+966 55 000 0000', party: 2 }, () => got.push(1)); document.querySelector('#overlay .mft .btn.p').click();
    const m = document.getElementById('msg-health').textContent; const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); return { got: got.length, m }; });
  ok('9 no booking (waitlist) → not sent: the server needs a reservation to find the recipient', wl.got === 0 && /for a booking only/.test(wl.m), JSON.stringify(wl));
  const wlBtn = await p.evaluate(() => { const S = __T.S; S.wait.push({ id: 'w-msg', name: 'Queue Guest', phone: '+966 55 1', party: 2, quote: 20, added: S.now, notes: '' }); S.qtab = 'waitlist'; __T.render(true);
    const b = [...document.querySelectorAll('#queue button')].find(x => /Waitlist messages need the waitlist backend/.test(x.title || '')); return b ? b.disabled : 'missing'; });
  ok('9 Tariq: waitlist message button disabled until the waitlist backend exists', wlBtn === true, String(wlBtn));
  const evade = await p.evaluate(() => ['حساسية من الفول السوداني', 'He is diabetic', 'she is pregnant', 'no walnut or almond', 'allеrgy', 'a l l e r g y', 'جلوتين', 'حليب'].filter(t => !__T.ALLERGY_RE.test(t)));
  ok('9 Rami F-3: Arabic, diabetic/pregnant, nut names, look-alike and spaced-out words all match', evade.length === 0, 'missed: ' + evade.join(' | '));
  const fp = await p.evaluate(() => ['طاولة بجانب النافذة، مفرش أبيض', 'ضيف من لبنان', 'Scrabble night, window seat', 'Welcome back Almondo', 'Peanuts-themed party room', 'milkshake bar', 'Mr Fish, table 4'].filter(t => __T.ALLERGY_RE.test(t)));
  ok('9 Tariq tuning: whole words — no prompt for أبيض, لبنان, Scrabble, Almondo, Peanuts-themed, milkshake, Mr Fish', fp.length === 0, fp.join(' | '));
  const mv = await p.evaluate(() => { const { S, TODAY, openRes } = __T; const r = S.res.find(x => x.date === TODAY && !(x.health || []).length && /lactose|celiac|allerg/i.test(x.request || '')); if (!r) return 'none'; openRes(r.id); return !!document.getElementById('al-move'); });
  ok('10 Rami F-2: request mentions an allergy with no seat entry → drawer asks to add it by seat (kitchen ticket would be empty)', mv === true, String(mv));
  // edit keeps confirmations
  await p.evaluate(id => __T.resForm({ ex: __T.S.res.find(x => x.id === id) }), r2.id).catch(() => {});
  // Tariq F-2: flagged free text → soft block at seating, choice + actor recorded, kitchen-only unstructured print
  const fx = await p.evaluate(() => { const { S, TODAY, render } = __T; const c = S.res.filter(x => x.date === TODAY && x.status === 'confirmed' && !(x.health || []).length);
    const a = c[0], b2 = c[1]; a.request = 'Mild nut allergy'; a.reqResolution = null; b2.request = 'Coeliac, please check'; b2.reqResolution = null; a.arrived = a.party; b2.arrived = b2.party;
    __T.applyStatus(a, 'arrived'); __T.applyStatus(b2, 'arrived'); S.seatFor = null; render(true); return { a: a.id, b: b2.id }; });
  await p.evaluate(() => { const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); });
  await p.evaluate(id => window.startSeating(__T.S.res.find(x => x.id === id)), fx.a); await p.waitForTimeout(60);
  ok('11 Tariq F-2: seating a flagged booking is soft-blocked with "Move to the allergy panel" / "Not an allergy"', await p.isVisible('#rf-move') && await p.isVisible('#rf-not') && await p.evaluate(() => !__T.S.seatFor));
  await p.click('#rf-not'); await p.waitForTimeout(60);
  const ra = await p.evaluate(id => { const r = __T.S.res.find(x => x.id === id); return { z: r.reqResolution, seatFor: __T.S.seatFor === r.id, log: r.log[0].txt }; }, fx.a);
  ok('11 "Not health" records the choice + actor, then seating continues; log has no request text', ra.z && ra.z.choice === 'not_health' && ra.z.by === 'u-host-1' && ra.seatFor && !/nut/i.test(ra.log), JSON.stringify(ra));
  await p.evaluate(() => { __T.S.seatFor = null; __T.render(true); });
  const kt2 = await p.evaluate(id => { const r = __T.S.res.find(x => x.id === id); window.kitchenTicket(r); const t = document.getElementById('kitchenSlip').textContent; const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); return t; }, fx.b);
  ok('12 unresolved: kitchen ticket prints the request under "UNSTRUCTURED – POSSIBLE ALLERGY – CHECK WITH GUEST"', /UNSTRUCTURED – POSSIBLE ALLERGY – CHECK WITH GUEST/.test(kt2) && /Coeliac, please check/.test(kt2), kt2);
  const ck2 = await p.evaluate(id => { const r = __T.S.res.find(x => x.id === id); __T.printCheck(r); return JSON.stringify(__T.checkPayload(r)); }, fx.b); await p.waitForTimeout(80);
  ok('12 still never on the check slip / payload', !/Coeliac/.test((await p.textContent('#checkSlip')) + ck2));
  await p.evaluate(() => { const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); });
  const sl = await p.evaluate(id => __T.HostAPI.enqueueNotesSlip(__T.S.res.find(x => x.id === id)).then(j => j.kind + JSON.stringify(j.payload), e => e.message), fx.b);
  ok('12 flagged booking can print a kitchen notes_slip (payload {})', sl === 'notes_slip{}', sl);
  await p.evaluate(id => window.startSeating(__T.S.res.find(x => x.id === id)), fx.b); await p.waitForTimeout(60);
  await p.click('#rf-move'); await p.waitForTimeout(80);
  ok('13 "Move to the allergy panel" opens the booking edit form', await p.locator('#health').count() === 1);
  ok('13 editor shows the hint "Allergies go in the allergy panel, per seat."', /Allergies go in the allergy panel, per seat\./.test(await p.textContent('#overlay')));
  await p.click('#h-add'); await p.fill('#health .hrow[data-seat="S1"] input[aria-label="Allergy or dietary need"]', 'Coeliac'); await p.click('#overlay .mft .btn.p'); await p.waitForTimeout(80);
  ok('13 Tariq: request text still matches → "Move to allergy panel" offered before confirm, nothing saved yet', await p.isVisible('#fo-move') && await p.isVisible('#fo-save') && await p.evaluate(id => !(__T.S.res.find(x => x.id === id).health || []).length, fx.b));
  await p.fill('#overlay textarea[placeholder^="What the guest"]', 'Window table please'); await p.click('#overlay .mft .btn.p'); await p.waitForTimeout(100);
  const rb = await p.evaluate(id => { const r = __T.S.res.find(x => x.id === id); return { open: window.reqFlagOpen(r), n: (r.health || []).length }; }, fx.b);
  ok('13 entries moved per seat + request text edited → matcher re-runs, flag cleared', rb.n === 1 && rb.open === false, JSON.stringify(rb));
  const keep = await p.evaluate(() => { const { S, TODAY } = __T; const r = S.res.find(x => x.date === TODAY && x.status === 'confirmed' && !(x.health || []).length && !x.reqResolution); r.request = 'Nut allergy at table'; return r.id; });
  await p.evaluate(id => __T.resForm({ res: __T.S.res.find(x => x.id === id) }), keep); await p.waitForTimeout(60); await p.click('#overlay .mft .btn.p'); await p.waitForTimeout(40); await p.click('#fo-save'); await p.waitForTimeout(80);
  ok('13 "Save with flag" saves but the flag stays open (seating still blocked)', await p.evaluate(id => window.reqFlagOpen(__T.S.res.find(x => x.id === id)), keep));
  await p.evaluate(() => { const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); });
  // Tariq request-field rule (final): flagged → fixed text outside panel/slip; unflagged → details card only; never searchable
  const rf = await p.evaluate(id => { const { S, render, openTable, openRes } = __T; const r = S.res.find(x => x.id === id); S.qtab = 'upcoming'; S.view = 'today'; render(true);
    const card = [...document.querySelectorAll('#queue .qi')].find(c => c.textContent.includes(r.name)); const q = card ? card.textContent : '';
    const u = S.res.find(x => x.date === __T.TODAY && x.status === 'confirmed' && x.id !== r.id && !(x.request || '')); u.request = 'Window seat for proposal'; render(true);
    const card2 = [...document.querySelectorAll('#queue .qi')].find(c => c.textContent.includes(u.name)); const q2 = card2 ? card2.textContent : '';
    openRes(u.id); const drawer = document.getElementById('drawer').textContent; S.q = 'proposal'; render(true); const hits = [...document.querySelectorAll('#queue .qi')].length; S.q = ''; S.drawer = null; render(true);
    return { flaggedCard: q.includes('Request flagged: may mention an allergy. Open allergy panel.') && !q.includes('Nut allergy'), unflaggedHidden: !!q2 && !q2.includes('Window seat for proposal'), drawer: drawer.includes('Window seat for proposal'), hits }; }, keep);
  ok('14 flagged: list shows only "Request flagged: may mention an allergy. Open allergy panel."', rf.flaggedCard, JSON.stringify(rf));
  ok('14 unflagged: not on list rows, only on the details card', rf.unflaggedHidden && rf.drawer, JSON.stringify(rf));
  ok('14 request text is never searchable', rf.hits === 0, JSON.stringify(rf));
  const tt = await p.evaluate(id => { const { S, TODAY, render } = __T; const r = S.res.find(x => x.id === id); const u = S.res.find(x => x.date === TODAY && x.tables.length && x.id !== r.id && x.status === 'confirmed'); u.request = 'Quiet corner for proposal';
    S.view = 'timeline'; render(true); const titles = [...document.querySelectorAll('.tl-bar')].map(b => b.title || '').join('|'); S.view = 'today'; S.qtab = 'upcoming'; render(true);
    const card = [...document.querySelectorAll('#queue .qi')].find(c => c.textContent.includes(u.name)); return { leak: /Quiet corner|Nut allergy/.test(titles), flagged: titles.includes('Request flagged: may mention an allergy'), emptyMark: card ? /✎\s*$/m.test(card.innerText) || card.innerText.includes('✎ \n') || /✎(?!\s*Request)/.test(card.innerText) : false }; }, keep);
  ok('14 timeline tooltips never carry request text (flagged shows the notice only)', !tt.leak && tt.flagged, JSON.stringify(tt));
  ok('14 queue card shows no request marker for an unflagged request', !tt.emptyMark, JSON.stringify(tt));
  const tv = await p.evaluate(id => { const { S, TODAY } = __T; const r = S.res.find(x => x.id === id); const u = S.res.find(x => x.date === TODAY && x.tables.length && x.id !== r.id && !(x.request || '').trim() && x.status === 'confirmed'); u.request = 'Corner booth for proposal';
    let err = null, t1 = '', t2 = ''; try { const ft = S.tables.find(t => !t.blocked && !S.res.some(z => z.date === TODAY && z.tables.includes(t.id))); const pf = window.Rfn(TODAY, S.now, 'Popup Flag', '', 2, [ft.id], 'confirmed', { request: 'Nut allergy here' }); window.openTableT(ft.id); t1 = document.getElementById('overlay').textContent; window.openTableT(u.tables[0]); t2 = document.getElementById('overlay').textContent; } catch (e) { err = e.message; }
    const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); return { err, flagged: (t1.includes('Request flagged: may mention an allergy. Open allergy panel.') || /allergy markers? · request flagged/.test(t1)) && !t1.includes('Nut allergy here'), unflaggedHidden: !t2.includes('Corner booth') }; }, keep);
  ok('14 table popup opens (no error) and follows the rule: flagged notice only, unflagged request hidden', !tv.err && tv.flagged && tv.unflaggedHidden, JSON.stringify(tv));
  // masked phones with logged reveal — manager/owner only (lead, P1b option B)
  const hostView = await p.evaluate(() => { const { S, TODAY, openRes } = __T; S.user.role = 'host'; const r = S.res.find(x => x.date === TODAY && x.phone); openRes(r.id); const d = document.getElementById('drawer');
    const out = { full: d.textContent.includes(r.phone), show: !!d.querySelector('.ph-show'), note: (d.querySelector('.ph-note') || {}).textContent || '', n: (S.phoneReveals || []).length };
    S.drawer = null; __T.resForm({ res: S.res.find(x => x.date === TODAY && x.phone && x.status === 'confirmed') }); out.edit = !!document.querySelector('#overlay .ph-edit'); out.ro = document.querySelector('#overlay input[inputmode="tel"]').readOnly;
    const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); __T.render(true); return out; });
  ok('15 host: masked only, no Show / Show to edit, "Manager can show"', !hostView.full && !hostView.show && !hostView.edit && hostView.ro && /Manager can show/.test(hostView.note), JSON.stringify(hostView));
  const ph = await p.evaluate(async () => { const { S, TODAY, openRes } = __T; S.user.role = 'manager'; const r = S.res.find(x => x.date === TODAY && x.phone); openRes(r.id); const d = document.getElementById('drawer');
    const before = d.textContent.includes(r.phone); const masked = d.querySelector('.ph-val').textContent; d.querySelector('.ph-show').click(); await new Promise(z => setTimeout(z, 20)); const after = d.querySelector('.ph-val').textContent === r.phone;
    const call = (S.revealCalls || []).slice(-1)[0];
    const rev = (S.phoneReveals || []).slice(-1)[0]; S.drawer = null; __T.render(true); return { before, masked, after, rev, call, rid: r.id, last4: r.phone.replace(/\D/g, '').slice(-4), revHasNum: JSON.stringify(rev).includes(r.phone.replace(/\D/g, '').slice(-6)) }; });
  ok('15 manager: drawer phone masked by default (last 4), full number only after an explicit tap', !ph.before && ph.masked === '•••• ' + ph.last4 && ph.after, JSON.stringify(ph));
  ok('15 booking reveal calls reveal_guest_phone(p_reservation_id) only (no reason)', ph.call && ph.call.fn === 'reveal_guest_phone' && JSON.stringify(ph.call.args) === JSON.stringify({ p_reservation_id: ph.rid }), JSON.stringify(ph.call));
  ok('15 reveal is logged with who/where, never the number', ph.rev && ph.rev.by === 'u-host-1' && ph.rev.ctx === 'reservation drawer' && !ph.revHasNum, JSON.stringify(ph.rev));
  const ed = await p.evaluate(async () => { const { S, TODAY } = __T; const r = S.res.find(x => x.date === TODAY && x.phone && x.status === 'confirmed'); __T.resForm({ res: r }); const i = document.querySelector('#overlay input[inputmode="tel"]');
    const v1 = i.value, ro = i.readOnly; document.querySelector('#overlay .ph-edit').click(); await new Promise(z => setTimeout(z, 20)); const v2 = i.value; const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); return { masked: v1.startsWith('•••• '), ro, full: v2 === r.phone }; });
  ok('15 booking editor: phone masked + read-only until "Show to edit" (logged)', ed.masked && ed.ro && ed.full, JSON.stringify(ed));
  // guest-level reveal needs a reason (reveal_guest_contact); not_found → "Not available"; bad reason → invalid_reason_code
  const gr = await p.evaluate(async () => { const { S, render, HostAPI } = __T; const g = Object.values(S.guests).find(x => x.phone); S.view = 'guests'; S.gsel = g.name.toLowerCase(); render(true);
    const btn = document.querySelector('.ph-show'); btn.click(); const sel = document.querySelector('.ph-reason'), go = document.querySelector('.ph-go');
    const gated = !!sel && go.disabled; sel.value = 'call_guest'; sel.dispatchEvent(new Event('change')); go.click(); await new Promise(z => setTimeout(z, 20));
    const shown = document.querySelector('.ph-val').textContent === g.phone, call = (S.revealCalls || []).slice(-1)[0];
    const bad = await HostAPI.revealContact({ guest: 'x', reason: 'curious' }, g.phone).then(() => 'ok', e => e.message);
    const orig = HostAPI.revealContact; HostAPI.revealContact = () => Promise.resolve({ result: 'not_found' }); render(true); document.querySelector('.ph-show').click();
    document.querySelector('.ph-reason').value = 'call_guest'; document.querySelector('.ph-reason').dispatchEvent(new Event('change')); document.querySelector('.ph-go').click(); await new Promise(z => setTimeout(z, 20));
    const na = /Not available/.test(document.querySelector('.ph').parentNode.textContent) && document.querySelector('.ph-val').textContent !== g.phone; HostAPI.revealContact = orig; S.view = 'floor'; render(true);
    return { gated, shown, call, bad, na }; });
  ok('15 guest reveal asks for a reason, then calls reveal_guest_contact(p_guest_id, p_reason)', gr.gated && gr.shown && gr.call.fn === 'reveal_guest_contact' && gr.call.args.p_reason === 'call_guest' && 'p_guest_id' in gr.call.args, JSON.stringify(gr));
  ok('15 reveal: not_found shows "Not available"; a bad reason is refused (invalid_reason_code)', gr.na && gr.bad === 'invalid_reason_code', JSON.stringify(gr));
  await p.evaluate(() => { __T.S.user.role = 'host'; });
  const ml = await p.evaluate(() => { const { S, TODAY } = __T; const r = S.res.find(x => x.date === TODAY && x.phone); __T.openRes(r.id); const b = [...document.querySelectorAll('#drawer button')].find(x => /^Message$/.test(x.textContent.trim())); if (b) b.click();
    const to = document.querySelector('#overlay .mono').textContent; const ok1 = !to.includes(r.phone) && /••••/.test(to); document.querySelector('#overlay .mft .btn.p').click(); const line = r.log[0].txt; __T.S.drawer = null; __T.render(true); return { ok1, line, num: line.includes(r.phone) }; });
  ok('15 message "To" masked and the log line carries no number', ml.ok1 && !ml.num && /on file/.test(ml.line), JSON.stringify(ml));
  const reo = await p.evaluate(id => { const r = __T.S.res.find(x => x.id === id); r.request = 'Mild nut allergy, and shellfish'; return window.reqFlagOpen(r); }, fx.a);
  ok('13 editing the request text re-opens the flag', reo === true);
  ok('0 JS errors', !errs.length, errs[0]);
  await b.close(); console.log('FAILS: ' + res.filter(x => !x).length + ' / ' + res.length);
})();
