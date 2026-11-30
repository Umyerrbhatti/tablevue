// iPad host: PDPL review (approved 29 Nov) — optional per-seat allergies on the host booking form, relayed badge +
// "Confirmed" at the table, kitchen-only output, no health text on checks or in WhatsApp/email, consent version + lang.
const { chromium } = require('playwright'); const fs = require('fs'); const path = require('path');
const FILE = path.resolve(process.argv[2] || path.join(__dirname, 'ipad-host-full.html'));
(async () => {
  const src = fs.readFileSync(FILE, 'utf8'); const k = src.lastIndexOf('})();\n</script>');
  const html = src.slice(0, k) + 'window.startSeating=startSeating;window.MSG_ON=MESSAGING_ENABLED;window.kitchenTicket=kitchenTicket;window.reqFlagOpen=reqFlagOpen;window.__T={S:S,resForm:resForm,openRes:openRes,printCheck:printCheck,checkPayload:checkPayload,msgModal:msgModal,MSG_TEMPLATES:MSG_TEMPLATES,ALLERGY_RE:ALLERGY_RE,HostAPI:HostAPI,TODAY:TODAY,render:render,applyStatus:applyStatus,arrivalSheet:arrivalSheet};\n' + src.slice(k);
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
  const sent = await p.evaluate(async () => { const out = []; __T.msgModal({ name: 'Relay Guest', phone: '+966 55 000 0000', party: 4, time: '8:00 PM' }, (k, t) => out.push(t));
    const ta = document.querySelector('#overlay textarea'); ta.value = 'Hi, noted: Coeliac for your guest'; document.querySelector('#overlay .mft .btn.p').click();
    const blocked = out.length === 0 && /may contain allergy or health details/.test(document.getElementById('msg-health').textContent) && !!document.getElementById('msg-anyway');
    const ta2 = document.querySelector('#overlay textarea'); ta2.value = 'Hi Relay, your table is confirmed for 8:00 PM.'; document.querySelector('#overlay .mft .btn.p').click();
    return { blocked, sentOk: out.length === 1 }; });
  ok('9 WhatsApp/email with allergy text gets a dismissible prompt (not sent yet); a normal message sends', sent.blocked && sent.sentOk, JSON.stringify(sent));
  const anyway = await p.evaluate(() => { const got = []; __T.msgModal({ name: 'Mr Fish', phone: '+966 55 000 0000', party: 2, time: '8:00 PM' }, (k, t) => got.push(t));
    document.querySelector('#overlay textarea').value = 'Your fish platter is ready'; document.querySelector('#overlay .mft .btn.p').click(); const first = got.length;
    document.getElementById('msg-anyway').click(); const rec = (__T.S.healthPrompts || []).slice(-1)[0];
    return { first, sent: got.length, rec: rec && { kind: rec.kind, action: rec.action, by: rec.by, hasText: JSON.stringify(rec).includes('platter') } }; });
  const ob = await p.evaluate(() => { const o = __T.S.msgOutbox || []; return { last: o[o.length - 1], prev: o[o.length - 2], enabled: window.MSG_ON }; });
  ok('9 Tariq: override flag goes to the server request; server check always required; kill switch off = nothing sent',
    ob.last && ob.last.health_override === true && ob.last.client_health_hit === true && ob.last.server_check === 'required' && ob.last.sent === false && ob.enabled === false && ob.prev && ob.prev.health_override === false, JSON.stringify(ob));
  ok('9 Tariq: never a hard block: "send anyway" sends and records who/when (no text)', anyway.first === 0 && anyway.sent === 1 && anyway.rec && anyway.rec.action === 'sent_anyway' && anyway.rec.by === 'u-host-1' && !anyway.rec.hasText, JSON.stringify(anyway));
  const evade = await p.evaluate(() => { const T = ['حساسية من الفول السوداني', 'He is diabetic', 'she is pregnant', 'no walnut or almond', 'allеrgy', 'a l l e r g y', 'جلوتين', 'حليب']; const out = [];
    T.forEach(txt => { const got = []; __T.msgModal({ name: 'Relay Guest', phone: '+966 55 000 0000', party: 4, time: '8:00 PM' }, (k, t) => got.push(t));
      document.querySelector('#overlay textarea').value = txt; document.querySelector('#overlay .mft .btn.p').click(); if (got.length) out.push(txt);
      const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); }); return out; });
  ok('9 Rami F-3: Arabic, diabetic/pregnant, nut names, look-alike and spaced-out words all trigger the prompt', evade.length === 0, 'sent: ' + evade.join(' | '));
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
  ok('11 "Not an allergy" records the choice + actor, then seating continues; log has no request text', ra.z && ra.z.choice === 'not_allergy' && ra.z.by === 'u-host-1' && ra.seatFor && !/nut/i.test(ra.log), JSON.stringify(ra));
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
  await p.click('#h-add'); await p.fill('#health .hrow[data-seat="S1"] input[aria-label="Allergy or dietary need"]', 'Coeliac'); await p.click('#overlay .mft .btn.p'); await p.waitForTimeout(100);
  const rb = await p.evaluate(id => { const r = __T.S.res.find(x => x.id === id); return { z: r.reqResolution, n: (r.health || []).length }; }, fx.b);
  ok('13 saving with a seat entry resolves the flag as "moved" with the actor', rb.n === 1 && rb.z && rb.z.choice === 'moved' && rb.z.by === 'u-host-1', JSON.stringify(rb));
  const reo = await p.evaluate(id => { const r = __T.S.res.find(x => x.id === id); r.request = 'Mild nut allergy, and shellfish'; return window.reqFlagOpen(r); }, fx.a);
  ok('13 editing the request text re-opens the flag', reo === true);
  ok('0 JS errors', !errs.length, errs[0]);
  await b.close(); console.log('FAILS: ' + res.filter(x => !x).length + ' / ' + res.length);
})();
