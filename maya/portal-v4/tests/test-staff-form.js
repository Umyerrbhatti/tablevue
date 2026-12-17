// Staff creation form (owner) — built to Idris's proposed staff-invite contract (17 Dec), not wired.
// Roles from data, permission-key gating, errors in English + Arabic, one-time password never kept.
// usage: PAGE=../index.html node tests/test-staff-form.js
const { chromium } = require('playwright'); const fs = require('fs'); const path = require('path');
const FILE = path.join(__dirname, process.env.PAGE || 'portal-v4.html');
const res = []; const ok = (n, c, d) => { res.push(!!c); console.log((c ? 'PASS ' : 'FAIL ') + n + (c ? '' : ' — ' + (d || ''))); };
const wait = ms => new Promise(z => setTimeout(z, ms));
(async () => {
  const b = await chromium.launch(); const errs = []; const logs = [];
  async function open(vw) {
    const p = await (await b.newContext({ viewport: vw })).newPage(); p.on('pageerror', e => errs.push(e.message)); p.on('console', m => logs.push(m.text()));
    let html = fs.readFileSync(FILE, 'utf8'); const k = html.lastIndexOf('})();');
    html = html.slice(0, k) + 'window.__T={setPerms:function(a){PORTAL_PERMS=a;syncStaffEntry()},setLive:function(x){STAFF_RPC_LIVE=x},S:S,RESTS:RESTS,PortalStaffAPI:PortalStaffAPI,staffForm:staffForm,staffValidate:staffValidate,staffNormPhone:staffNormPhone,refreshStaffPerms:refreshStaffPerms};\n' + html.slice(k);
    await p.route('file://' + FILE, r => r.fulfill({ contentType: 'text/html', body: html })); await p.route(/fonts|google/, r => r.abort());
    await p.route(/tablevue-core\.js|qrcode\.js/, r => r.fulfill({ contentType: 'text/javascript', body: fs.readFileSync(path.join(path.dirname(FILE), r.request().url().split('/').pop())) }));
    await p.goto('file://' + FILE); await p.waitForTimeout(300); return p;
  }
  const closeAll = p => p.evaluate(() => { const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); });
  const p = await open({ width: 1280, height: 900 });
  await p.click('.nav-item[data-screen=settings]'); await p.waitForTimeout(60);
  ok('1 Settings → Team Access has "+ Add staff member" (owner)', await p.isVisible('#btn-add-staff'));
  await p.click('#btn-add-staff'); await p.waitForTimeout(60);
  ok('1 form: full name, email, optional mobile, role, access mode', await p.isVisible('#sf-name') && await p.isVisible('#sf-email') && await p.isVisible('#sf-phone') && await p.isVisible('#sf-roles') && await p.isVisible('#sf-modes'));
  ok('1 "why we keep this number" stays hidden until a mobile is typed; invite is the default mode', !(await p.isVisible('#sf-purpose-row')) && await p.isChecked('#sf-mode-invite'));
  const roles = await p.$$eval('#sf-roles input[type=radio]', a => a.map(x => x.value));
  ok('2 role picker lists this restaurant\'s roles from data (manager, host)', roles.join() === 'manager,host', roles.join());
  await closeAll(p); await p.evaluate(() => { const { S, RESTS } = window.__T; RESTS[S.rid].staffRoles.push({ role_key: 'supervisor', display_name: 'Supervisor', display_name_ar: 'مشرف' }, { role_key: 'barista', display_name: 'Barista', display_name_ar: null }); window.__T.staffForm(); }); await p.waitForTimeout(60);
  ok('2 not hard-coded: custom roles in restaurant_roles appear (display_name_ar shown when present)', (await p.$$eval('#sf-roles input[type=radio]', a => a.map(x => x.value))).join() === 'manager,host,supervisor,barista' && /مشرف/.test(await p.textContent('#sf-roles')));
  ok('2 system roles are labelled by role_key in EN + AR; a custom role without Arabic falls back to English only', await p.evaluate(() => { const t = id => document.querySelector('label[for=sf-role-' + id + ']').textContent; return /Manager/.test(t('manager')) && /مدير/.test(t('manager')) && /Host/.test(t('host')) && /مضيف/.test(t('host')) && /^Barista$/.test(t('barista').trim()); }));
  // empty submit
  await p.click('#sf-save'); await p.waitForTimeout(40);
  const e1 = await p.evaluate(() => { const g = id => document.getElementById(id); const two = el => !!el && !!el.querySelector('[lang=en]') && !!el.querySelector('[lang=ar][dir=rtl]') && /[\u0600-\u06FF]/.test(el.querySelector('[lang=ar]').textContent);
    return { name: two(g('sf-name-err')), email: two(g('sf-email-err')), role: two(g('sf-role-err')), phoneEmpty: g('sf-phone-err').textContent === '', summary: two(g('sf-summary')),
      inv: g('sf-name').getAttribute('aria-invalid') === 'true' && g('sf-roles').getAttribute('aria-invalid') === 'true', focus: document.activeElement && document.activeElement.id, described: g('sf-name').getAttribute('aria-describedby') === 'sf-name-err' }; });
  ok('3 empty save: errors on name, email and role in English AND Arabic (rtl), plus a summary; the optional mobile has none', e1.name && e1.email && e1.role && e1.phoneEmpty && e1.summary, JSON.stringify(e1));
  ok('3 errors are linked (aria-invalid, aria-describedby) and focus goes to the first bad field', e1.inv && e1.described && e1.focus === 'sf-name', JSON.stringify(e1));
  // phone → purpose required
  await p.fill('#sf-phone', '0551234567'); await p.waitForTimeout(20);
  ok('4 typing a mobile shows "why we keep this number" (shift contact / emergency call-out)', await p.isVisible('#sf-purpose-row') && (await p.$$eval('#sf-purposes input', a => a.map(x => x.value))).join() === 'shift_contact,emergency_callout');
  await p.fill('#sf-name', 'Sara Al-Qahtani'); await p.fill('#sf-email', 'sara@example.com'); await p.check('#sf-role-host'); await p.click('#sf-save'); await p.waitForTimeout(40);
  ok('4 a mobile without a purpose is refused (phone_purpose_required, EN + AR)', /Choose why we keep this number/.test(await p.textContent('#sf-purpose-err')) && /سبب الاحتفاظ/.test(await p.textContent('#sf-purpose-err')));
  await p.fill('#sf-phone', '12345'); await p.check('#sf-purpose-shift_contact'); await p.click('#sf-save'); await p.waitForTimeout(40);
  ok('4 invalid mobile (invalid_phone, EN + AR)', /Saudi mobile/.test(await p.textContent('#sf-phone-err')) && /جوال سعودي/.test(await p.textContent('#sf-phone-err')));
  await p.fill('#sf-phone', ''); await p.waitForTimeout(20);
  ok('4 clearing the mobile hides and clears the purpose', !(await p.isVisible('#sf-purpose-row')) && !(await p.isChecked('#sf-purpose-shift_contact')));
  const norm = await p.evaluate(() => { const n = window.__T.staffNormPhone; return [n('0551234567'), n('+966 55 123 4567'), n('٠٥٥١٢٣٤٥٦٧'), n('00966551234567'), n('0451234567')]; });
  ok('4 mobile accepts 05…, +966 5…, Arabic digits and 00966; landlines refused', norm.slice(0, 4).every(x => x === '+966551234567') && norm[4] === null, JSON.stringify(norm));
  await p.fill('#sf-name', 'Sara<img src=x onerror=window.__x=1>'); await p.click('#sf-save'); await p.waitForTimeout(40);
  ok('4 markup in the name is refused as text and never rendered', /letters, spaces/.test(await p.textContent('#sf-name-err')) && !(await p.evaluate(() => window.__x)) && !(await p.$('#overlay img')));
  const lg = await p.evaluate(() => window.__T.staffValidate({ name: 'x'.repeat(81), email: 'a@b.co', role: 'host', mode: 'invite' }, [{ role_key: 'host' }]).errors);
  ok('4 name longer than 80 characters is refused (server limit 1–80)', lg.name === 'name_long', JSON.stringify(lg));
  // valid draft: body shape per contract
  await p.fill('#sf-name', 'فاطمة الحربي'); await p.fill('#sf-email', 'Fatima.H@Example.com'); await p.fill('#sf-phone', '055 123 4567'); await p.check('#sf-purpose-emergency_callout'); await p.check('#sf-mode-handover'); await p.click('#sf-save'); await p.waitForTimeout(60);
  const d = await p.evaluate(() => ({ drafts: window.__T.S.staffDrafts, open: document.getElementById('overlay').classList.contains('on'), toast: document.getElementById('toast').textContent }));
  ok('5 valid save (not wired) keeps a local draft with the staff-invite body: restaurant_id, full_name, email, phone_e164, phone_purpose, role, mode',
    d.drafts && d.drafts.length === 1 && JSON.stringify(d.drafts[0]) === JSON.stringify({ restaurant_id: 'kilo-jeddah', full_name: 'فاطمة الحربي', email: 'fatima.h@example.com', role: 'host', mode: 'handover', phone_e164: '+966551234567', phone_purpose: 'emergency_callout' }) && !d.open && /Nothing was sent/.test(d.toast), JSON.stringify(d));
  const noPh = await p.evaluate(() => window.__T.staffValidate({ name: 'Ali', email: 'a@b.co', role: 'host', mode: 'invite' }, [{ role_key: 'host' }]).body);
  ok('5 without a mobile the body has no phone_e164 or phone_purpose', !('phone_e164' in noPh) && !('phone_purpose' in noPh), JSON.stringify(noPh));
  // live path with a fake Edge Function client: server errors map to fields, EN + AR
  async function liveTry(answer, fill) {
    await closeAll(p);
    await p.evaluate(a => { window.__calls = []; window.TV_SUPABASE = { functions: { invoke: (fn, o) => { window.__calls.push([fn, o.body]); return Promise.resolve(a); } } }; window.__T.setLive(true); window.__T.staffForm(); }, answer); await p.waitForTimeout(40);
    await p.fill('#sf-name', fill.name || 'Omar Saleh'); await p.fill('#sf-email', 'omar@example.com'); await p.check('#sf-role-host'); if (fill.mode) await p.check('#sf-mode-' + fill.mode);
    await p.click('#sf-save'); await p.waitForTimeout(60);
  }
  const map = [['duplicate_email', 'sf-email-err', /already uses this email/, /مستخدم بالفعل/], ['role_not_allowed', 'sf-role-err', /can’t be given/, /لا يمكن منح/], ['invalid_name', 'sf-name-err', /did not accept this name/, /لم يقبل الخادم/],
    ['not_owner', 'sf-summary', /Only the owner/, /للمالك فقط/], ['rate_limited', 'sf-summary', /Too many attempts/, /محاولات كثيرة/], ['boom', 'sf-summary', /Nothing was saved/, /لم يُحفظ شيء/]];
  const got = [];
  for (const [code, el, en, arx] of map) { await liveTry({ data: { error: code }, error: { message: 'x' } }, {}); const t = await p.textContent('#' + el); got.push(code + ':' + (en.test(t) && arx.test(t))); }
  ok('6 server errors map to the right field / summary in English and Arabic (duplicate_email, role_not_allowed, invalid_name, not_owner, rate_limited, unknown)', got.every(x => /true$/.test(x)), got.join(' '));
  const call = await p.evaluate(() => window.__calls[0]);
  ok('6 live call is functions.invoke("staff-invite", {body})', call && call[0] === 'staff-invite' && call[1].email === 'omar@example.com' && call[1].mode === 'invite', JSON.stringify(call));
  // handover: one-time password shown once, never kept or logged
  await liveTry({ data: { staff_id: 's-1', mode: 'handover', temp_password: 'Tmp-7Q9x-Kp2', must_change_password: true, expires_at: '2026-12-20T09:00:00Z' }, error: null }, { mode: 'handover' });
  const pw = await p.evaluate(() => ({ shown: (document.getElementById('sf-temp-pw') || {}).textContent, drafts: JSON.stringify(window.__T.S.staffDrafts || []), state: JSON.stringify(window.__T.S).includes('Tmp-7Q9x') }));
  ok('7 handover: the one-time password is shown once on its own screen', pw.shown === 'Tmp-7Q9x-Kp2', JSON.stringify(pw));
  ok('7 handover screen says they must change it at first sign-in and when it stops working (EN + AR)', await p.evaluate(() => { const m = document.getElementById('sf-pw-must'), e = document.getElementById('sf-pw-exp'); return !!m && /first time they sign in/.test(m.textContent) && /أول تسجيل دخول/.test(m.textContent) && !!e && /20 Dec/.test(e.textContent) && /تنتهي صلاحية/.test(e.textContent); }));
  ok('7 the password is not kept in app state or drafts, and not logged to the console', !pw.state && !pw.drafts.includes('Tmp-7Q9x') && !logs.some(l => l.includes('Tmp-7Q9x')), JSON.stringify(pw));
  await p.click('#sf-pw-done'); await p.waitForTimeout(30);
  ok('7 "Done" closes it and the password is gone from the page', !(await p.$('#sf-temp-pw')) && !(await p.evaluate(() => document.body.innerText.includes('Tmp-7Q9x'))));
  await liveTry({ data: { staff_id: 's-2', mode: 'invite', invite_expires_at: '2026-12-18T09:00:00Z' }, error: null }, {});
  ok('7 invite: closes and confirms the email was sent', !(await p.evaluate(() => document.getElementById('overlay').classList.contains('on'))) && /Invite sent to omar@example.com\. The link works until 18 Dec/.test(await p.textContent('#toast')));
  await p.evaluate(() => { window.__T.setLive(false); window.TV_SUPABASE = null; });
  // roles: empty and failing
  await closeAll(p); await p.evaluate(() => { const { S, RESTS } = window.__T; RESTS[S.rid].staffRoles = []; window.__T.staffForm(); }); await p.waitForTimeout(40);
  ok('8 no roles: says so (EN + AR) and Save is disabled', /no roles set up/.test(await p.textContent('#sf-roles')) && /لم يتم إعداد/.test(await p.textContent('#sf-roles')) && await p.isDisabled('#sf-save'));
  await closeAll(p); await p.evaluate(() => { window.__orig = window.__T.PortalStaffAPI.listStaffRoles; window.__T.PortalStaffAPI.listStaffRoles = () => Promise.reject(new Error('x')); window.__T.staffForm(); }); await p.waitForTimeout(40);
  ok('8 roles fail to load: error (EN + AR) with "Try again"; Save disabled', await p.isVisible('#sf-roles-retry') && /تعذّر/.test(await p.textContent('#sf-roles')) && await p.isDisabled('#sf-save'));
  await p.evaluate(() => { const { S, RESTS } = window.__T; RESTS[S.rid].staffRoles = [{ role_key: 'host', is_system: true }]; window.__T.PortalStaffAPI.listStaffRoles = window.__orig; }); await p.click('#sf-roles-retry'); await p.waitForTimeout(40);
  ok('8 "Try again" reloads the roles', (await p.$$eval('#sf-roles input[type=radio]', a => a.length)) === 1 && !(await p.isDisabled('#sf-save')));
  // permission keys, not role names
  await closeAll(p); await p.evaluate(() => { window.__T.setPerms(['staff.assign', 'bookings.manage']); /* a manager: can assign, cannot create */ window.__T.staffForm(); });
  const gate = await p.evaluate(() => ({ hidden: document.getElementById('btn-add-staff').hidden, modal: !!document.getElementById('sf-name') }));
  ok('9 gated by permission key: without "roles.manage" (e.g. a manager holding only staff.assign) the entry point is hidden and the form will not open', gate.hidden && !gate.modal, JSON.stringify(gate));
  await p.evaluate(() => { window.__T.setPerms(['roles.manage']); });
  ok('9 with "roles.manage" (owner) the entry point shows', !(await p.evaluate(() => document.getElementById('btn-add-staff').hidden)));
  await p.evaluate(async () => { window.__T.PortalStaffAPI.myPermissions = () => Promise.reject(new Error('down')); await window.__T.refreshStaffPerms(); });
  ok('9 if permissions cannot be loaded, the entry point stays hidden (fail closed)', await p.evaluate(() => document.getElementById('btn-add-staff').hidden));
  // phone width
  const m = await open({ width: 390, height: 844 });
  await m.evaluate(() => window.__T.staffForm()); await m.fill('#sf-phone', '0551234567'); await m.waitForTimeout(60);
  const lay = await m.evaluate(() => ({ ov: document.documentElement.scrollWidth - innerWidth, small: [...document.querySelectorAll('#overlay button, #overlay input.form-input, #overlay label.card2')].filter(e => e.getBoundingClientRect().height < 36).map(e => e.id || e.className) }));
  ok('10 phone width (390px): no horizontal overflow; controls are touch-sized', lay.ov <= 1 && lay.small.length === 0, JSON.stringify(lay));
  await m.screenshot({ path: path.join(__dirname, 'staff-form-mobile.png'), fullPage: false });
  const q = await open({ width: 1280, height: 1000 }); await q.evaluate(() => window.__T.staffForm()); await q.fill('#sf-phone', '055'); await q.click('#sf-save'); await q.waitForTimeout(40); await q.screenshot({ path: path.join(__dirname, 'staff-form-errors.png') });
  ok('0 no JS errors', !errs.length, errs[0]);
  await b.close(); console.log('FAILS: ' + res.filter(x => !x).length + ' / ' + res.length);
})();
