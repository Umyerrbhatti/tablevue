// Staff creation form (owner) — layout only, not wired (lead 17 Dec). Roles come from data, errors in English + Arabic.
// usage: PAGE=../index.html node tests/test-staff-form.js
const { chromium } = require('playwright'); const fs = require('fs'); const path = require('path');
const FILE = path.join(__dirname, process.env.PAGE || 'portal-v4.html');
const res = []; const ok = (n, c, d) => { res.push(!!c); console.log((c ? 'PASS ' : 'FAIL ') + n + (c ? '' : ' — ' + (d || ''))); };
(async () => {
  const b = await chromium.launch(); const errs = [];
  async function open(vw) {
    const p = await (await b.newContext({ viewport: vw })).newPage(); p.on('pageerror', e => errs.push(e.message));
    let html = fs.readFileSync(FILE, 'utf8'); const k = html.lastIndexOf('})();');
    html = html.slice(0, k) + 'window.__T={setOrgRole:function(r){PORTAL_ORG_ROLE=r;syncStaffEntry()},S:S,RESTS:RESTS,PortalStaffAPI:PortalStaffAPI,staffForm:staffForm,staffValidate:staffValidate,staffNormPhone:staffNormPhone};\n' + html.slice(k);
    await p.route('file://' + FILE, r => r.fulfill({ contentType: 'text/html', body: html })); await p.route(/fonts|google/, r => r.abort());
    await p.route(/tablevue-core\.js|qrcode\.js/, r => r.fulfill({ contentType: 'text/javascript', body: fs.readFileSync(path.join(path.dirname(FILE), r.request().url().split('/').pop())) }));
    await p.goto('file://' + FILE); await p.waitForTimeout(300); return p;
  }
  const p = await open({ width: 1280, height: 900 });
  await p.click('.nav-item[data-screen=settings]'); await p.waitForTimeout(60);
  ok('1 Settings → Team Access has "+ Add staff member"', await p.isVisible('#btn-add-staff'));
  await p.click('#btn-add-staff'); await p.waitForTimeout(60);
  ok('1 form opens with full name, email, mobile and role', await p.isVisible('#sf-name') && await p.isVisible('#sf-email') && await p.isVisible('#sf-phone') && await p.isVisible('#sf-roles'));
  const roles = await p.$$eval('#sf-roles input[type=radio]', a => a.map(x => x.value));
  ok('2 role picker lists this restaurant\'s roles from data (manager, host)', roles.join() === 'manager,host', roles.join());
  // data-driven: change the restaurant's roles and reopen
  await p.evaluate(() => { const { S, RESTS } = window.__T; RESTS[S.rid].staffRoles.push({ key: 'supervisor', en: 'Supervisor', ar: 'مشرف', desc_en: 'Floor lead', desc_ar: 'قائد الصالة' }); document.querySelector('.xbtn').click(); window.__T.staffForm(); });
  await p.waitForTimeout(60);
  const roles2 = await p.$$eval('#sf-roles input[type=radio]', a => a.map(x => x.value));
  ok('2 not hard-coded: a role added to the restaurant\'s data appears in the picker', roles2.join() === 'manager,host,supervisor', roles2.join());
  ok('2 each role shows its English and Arabic name', /Supervisor/.test(await p.textContent('#sf-roles')) && /مشرف/.test(await p.textContent('#sf-roles')));
  // empty submit
  await p.click('#sf-save'); await p.waitForTimeout(40);
  const e1 = await p.evaluate(() => { const g = id => document.getElementById(id); const two = el => !!el.querySelector('[lang=en]') && !!el.querySelector('[lang=ar][dir=rtl]') && /[\u0600-\u06FF]/.test(el.querySelector('[lang=ar]').textContent);
    return { name: two(g('sf-name-err')), email: two(g('sf-email-err')), phone: two(g('sf-phone-err')), role: two(g('sf-role-err')), summary: getComputedStyle(g('sf-summary')).display !== 'none' && two(g('sf-summary')),
      inv: g('sf-name').getAttribute('aria-invalid') === 'true' && g('sf-email').getAttribute('aria-invalid') === 'true', focus: document.activeElement && document.activeElement.id, alert: g('sf-name-err').getAttribute('role') === 'alert', described: g('sf-name').getAttribute('aria-describedby') === 'sf-name-err' }; });
  ok('3 empty save: an error on every field, each in English AND Arabic (rtl), plus a summary', e1.name && e1.email && e1.phone && e1.role && e1.summary, JSON.stringify(e1));
  ok('3 errors are announced and linked: role=alert, aria-invalid, aria-describedby; focus goes to the first bad field', e1.inv && e1.alert && e1.described && e1.focus === 'sf-name', JSON.stringify(e1));
  // specific errors
  await p.fill('#sf-name', 'A'); await p.fill('#sf-email', 'not-an-email'); await p.fill('#sf-phone', '12345'); await p.click('#sf-save'); await p.waitForTimeout(40);
  const e2 = await p.evaluate(() => ['sf-name-err', 'sf-email-err', 'sf-phone-err'].map(id => document.getElementById(id).textContent));
  ok('4 specific messages: name too short, invalid email, invalid Saudi mobile', /too short/.test(e2[0]) && /قصير/.test(e2[0]) && /valid email/.test(e2[1]) && /بريدًا إلكترونيًا صحيحًا/.test(e2[1]) && /Saudi mobile/.test(e2[2]) && /جوال سعودي/.test(e2[2]), JSON.stringify(e2));
  await p.fill('#sf-name', 'Sara<img src=x onerror=window.__x=1>'); await p.click('#sf-save'); await p.waitForTimeout(40);
  ok('4 markup in the name is refused as text and never rendered', /letters, spaces/.test(await p.textContent('#sf-name-err')) && !(await p.evaluate(() => window.__x)) && !(await p.$('#overlay img')));
  const norm = await p.evaluate(() => { const n = window.__T.staffNormPhone; return [n('0551234567'), n('+966 55 123 4567'), n('٠٥٥١٢٣٤٥٦٧'), n('00966551234567'), n('0451234567')]; });
  ok('4 mobile accepts 05…, +966 5…, Arabic digits and 00966; landlines refused', norm.slice(0, 4).every(x => x === '+966551234567') && norm[4] === null, JSON.stringify(norm));
  const ar = await p.evaluate(() => window.__T.staffValidate({ name: 'فاطمة الحربي', email: 'f@example.com', phone: '0551234567', role: 'host' }, [{ key: 'host' }], []).errors);
  ok('4 Arabic names are valid', Object.keys(ar).length === 0, JSON.stringify(ar));
  const un = await p.evaluate(() => window.__T.staffValidate({ name: 'Sara Ali', email: 's@example.com', phone: '0551234567', role: 'owner' }, [{ key: 'host' }], []).errors);
  ok('4 a role that is not in the restaurant\'s list is refused', un.role === 'role_unknown', JSON.stringify(un));
  // valid save → local draft only
  await p.fill('#sf-name', 'Sara Al-Qahtani'); await p.fill('#sf-email', 'Sara.Q@Example.com'); await p.fill('#sf-phone', '055 123 4567'); await p.check('#sf-role-host'); await p.click('#sf-save'); await p.waitForTimeout(60);
  const d = await p.evaluate(() => ({ drafts: window.__T.S.staffDrafts, open: document.getElementById('overlay').classList.contains('on'), toast: document.getElementById('toast').textContent }));
  ok('5 valid save keeps a local draft only (not sent) with a clean payload', d.drafts && d.drafts.length === 1 && JSON.stringify(d.drafts[0]) === JSON.stringify({ p_restaurant_id: 'kilo-jeddah', p_full_name: 'Sara Al-Qahtani', p_email: 'sara.q@example.com', p_phone_e164: '+966551234567', p_role: 'host' }) && !d.open && /Nothing was sent/.test(d.toast), JSON.stringify(d));
  // roles: empty and failing
  await p.evaluate(() => { const { S, RESTS } = window.__T; RESTS[S.rid].staffRoles = []; window.__T.staffForm(); }); await p.waitForTimeout(40);
  ok('6 no roles: says so (EN + AR) and Save is disabled', /no roles set up/.test(await p.textContent('#sf-roles')) && /لم يتم إعداد/.test(await p.textContent('#sf-roles')) && await p.isDisabled('#sf-save'));
  await p.evaluate(() => { window.__orig = window.__T.PortalStaffAPI.listStaffRoles; window.__T.PortalStaffAPI.listStaffRoles = () => Promise.reject(new Error('x')); document.querySelector('.xbtn').click(); window.__T.staffForm(); }); await p.waitForTimeout(40);
  ok('6 roles fail to load: error (EN + AR) with "Try again", Save disabled', await p.isVisible('#sf-roles-retry') && /تعذّر/.test(await p.textContent('#sf-roles')) && await p.isDisabled('#sf-save'));
  await p.evaluate(() => { const { S, RESTS } = window.__T; RESTS[S.rid].staffRoles = [{ key: 'host', en: 'Host', ar: 'مضيف' }]; window.__T.PortalStaffAPI.listStaffRoles = window.__orig; }); await p.click('#sf-roles-retry'); await p.waitForTimeout(40);
  ok('6 "Try again" reloads the roles', (await p.$$eval('#sf-roles input[type=radio]', a => a.length)) === 1 && !(await p.isDisabled('#sf-save')));
  await p.click('.xbtn');
  // phone width
  const m = await open({ width: 390, height: 844 });
  await m.evaluate(() => window.__T.staffForm()); await m.waitForTimeout(60);
  const lay = await m.evaluate(() => ({ ov: document.documentElement.scrollWidth - innerWidth, small: [...document.querySelectorAll('#overlay button, #overlay input.form-input, #overlay label.sf-role')].filter(e => e.getBoundingClientRect().height < 36).map(e => e.id || e.tagName) }));
  ok('7 phone width (390px): no horizontal overflow; controls are touch-sized', lay.ov <= 1 && lay.small.length === 0, JSON.stringify(lay));
  await m.screenshot({ path: path.join(__dirname, 'staff-form-mobile.png') });
  await p.evaluate(() => window.__T.staffForm()); await p.waitForTimeout(40); await p.click('#sf-save'); await p.waitForTimeout(40); await p.screenshot({ path: path.join(__dirname, 'staff-form-errors.png') });
  await p.evaluate(() => { const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); window.__T.setOrgRole('manager'); window.__T.staffForm(); });
  const mg = await p.evaluate(() => ({ btnHidden: document.getElementById('btn-add-staff').hidden, modal: !!document.getElementById('sf-name') }));
  ok('8 owner only: for a manager the entry point is hidden and the form will not open', mg.btnHidden && !mg.modal, JSON.stringify(mg));
  await p.evaluate(() => window.__T.setOrgRole('owner'));
  ok('8 owner sees the entry point', !(await p.evaluate(() => document.getElementById('btn-add-staff').hidden)));
  ok('0 no JS errors', !errs.length, errs[0]);
  await b.close(); console.log('FAILS: ' + res.filter(x => !x).length + ' / ' + res.length);
})();
