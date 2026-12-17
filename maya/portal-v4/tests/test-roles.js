// Roles & permissions (owner) — layout only, not wired (Umair via lead, 17 Dec, option B).
// Custom role + permission checklist (restricted greyed out), assign to staff, EN + AR, owner-gated.
// usage: PAGE=../index.html node tests/test-roles.js
const { chromium } = require('playwright'); const fs = require('fs'); const path = require('path');
const FILE = path.join(__dirname, process.env.PAGE || 'portal-v4.html');
const res = []; const ok = (n, c, d) => { res.push(!!c); console.log((c ? 'PASS ' : 'FAIL ') + n + (c ? '' : ' — ' + (d || ''))); };
(async () => {
  const b = await chromium.launch(); const errs = [];
  async function open(vw) {
    const p = await (await b.newContext({ viewport: vw })).newPage(); p.on('pageerror', e => errs.push(e.message));
    let html = fs.readFileSync(FILE, 'utf8'); const k = html.lastIndexOf('})();');
    html = html.slice(0, k) + 'window.__T={setPerms:function(a){PORTAL_PERMS=a;syncStaffEntry()},S:S,RESTS:RESTS,PERM_CATALOGUE:PERM_CATALOGUE,roleValidate:roleValidate,roleEditor:roleEditor,renderRolesPanel:renderRolesPanel,staffForm:staffForm};\n' + html.slice(k);
    await p.route('file://' + FILE, r => r.fulfill({ contentType: 'text/html', body: html })); await p.route(/fonts|google/, r => r.abort());
    await p.route(/tablevue-core\.js|qrcode\.js/, r => r.fulfill({ contentType: 'text/javascript', body: fs.readFileSync(path.join(path.dirname(FILE), r.request().url().split('/').pop())) }));
    await p.goto('file://' + FILE); await p.waitForTimeout(300); return p;
  }
  const p = await open({ width: 1280, height: 1000 });
  await p.click('.nav-item[data-screen=settings]'); await p.waitForTimeout(60);
  ok('1 owner sees "Roles & permissions" with the built-in Manager and Host (EN + AR)', await p.isVisible('#roles-panel') && /Manager/.test(await p.textContent('#roles-panel')) && /مدير/.test(await p.textContent('#roles-panel')) && /مضيف/.test(await p.textContent('#roles-panel')));
  ok('1 built-in roles cannot be edited (no Edit button), only assigned', !(await p.$('[data-role=manager] [data-act=edit-role]')) && !!(await p.$('[data-role=host] [data-act=assign-role]')));
  await p.click('#btn-new-role'); await p.waitForTimeout(50);
  const cat = await p.evaluate(() => ({ boxes: document.querySelectorAll('#rf-perms input[type=checkbox]').length, n: window.__T.PERM_CATALOGUE.length, groups: document.querySelectorAll('#rf-perms fieldset legend').length,
    labels: [...document.querySelectorAll('#rf-perms .perm-item')].every(l => /[\u0600-\u06FF]/.test(l.textContent) && /[A-Za-z]/.test(l.textContent)) }));
  ok('2 checklist: one tick box per permission in the catalogue, grouped, each labelled in English and Arabic', cat.boxes === cat.n && cat.groups >= 4 && cat.labels, JSON.stringify(cat));
  const lock = await p.evaluate(() => { const L = [...document.querySelectorAll('#rf-perms .perm-item.locked')]; return { n: L.length, allDisabled: L.every(l => l.querySelector('input').disabled), note: L.every(l => /Only the Manager role holds this/.test(l.textContent) && /دور المدير فقط/.test(l.textContent)),
    described: L.every(l => { const i = l.querySelector('input'); const d = document.getElementById(i.getAttribute('aria-describedby')); return !!d && /Manager/.test(d.textContent); }), grey: L.every(l => parseFloat(getComputedStyle(l).opacity) < 1),
    keys: L.map(l => l.dataset.perm) }; });
  ok('3 restricted permissions are greyed out, can\'t be ticked, and say "Only the Manager role holds this" (EN + AR), linked by aria-describedby', lock.n >= 1 && lock.allDisabled && lock.note && lock.described && lock.grey, JSON.stringify(lock));
  await p.click('.perm-item.locked', { force: true }); await p.waitForTimeout(20);
  ok('3 clicking a restricted permission does nothing', !(await p.evaluate(() => [...document.querySelectorAll('.perm-item.locked input')].some(i => i.checked))));
  // empty save
  await p.click('#rf-save'); await p.waitForTimeout(30);
  const e1 = await p.evaluate(() => ({ name: document.getElementById('rf-name-err').textContent, perms: document.getElementById('rf-perms-err').textContent, sum: document.getElementById('rf-summary').textContent, inv: document.getElementById('rf-name').getAttribute('aria-invalid'), focus: document.activeElement.id }));
  ok('4 empty save: name and "tick at least one" errors in English and Arabic, plus a summary; focus on the name', /Enter a role name/.test(e1.name) && /أدخل اسم الدور/.test(e1.name) && /at least one/.test(e1.perms) && /صلاحية واحدة/.test(e1.perms) && /highlighted/.test(e1.sum) && e1.inv === 'true' && e1.focus === 'rf-name', JSON.stringify(e1));
  for (const nm of ['Manager', 'owner', 'ADMIN']) { await p.fill('#rf-name', nm); await p.click('#rf-save'); await p.waitForTimeout(20); }
  ok('4 reserved names refused (owner, manager, host, admin, platform), EN + AR', /reserved/.test(await p.textContent('#rf-name-err')) && /محجوز/.test(await p.textContent('#rf-name-err')));
  const v = await p.evaluate(() => { const f = window.__T.roleValidate; return { restr: f({ name: 'Floor lead', perms: ['bookings.view', 'deposits.refund'] }, [], null).errors.perms, long: f({ name: 'x'.repeat(41), perms: ['bookings.view'] }, [], null).errors.name, bogus: f({ name: 'Floor lead', perms: ['nope.key', 'bookings.view'] }, [], null).body.permissions }; });
  ok('4 a restricted key can\'t be saved even if forced; long names refused; unknown keys dropped', v.restr === 'restricted' && v.long === 'name_long' && v.bogus.join() === 'bookings.view', JSON.stringify(v));
  // valid create
  await p.fill('#rf-name', 'Floor lead'); await p.fill('#rf-name-ar', 'قائد الصالة');
  for (const k of ['bookings-view', 'bookings-manage', 'floor-seat', 'floor-move']) await p.check('#rf-p-' + k);
  ok('5 the counter follows the ticks (EN + AR)', /4 selected/.test(await p.textContent('#rf-count')) && /4 محددة/.test(await p.textContent('#rf-count')));
  await p.click('#rf-save'); await p.waitForTimeout(50);
  const d = await p.evaluate(() => ({ drafts: window.__T.S.roleDrafts, row: (document.querySelector('[data-role=floor_lead]') || {}).textContent, toast: document.getElementById('toast').textContent }));
  ok('5 save keeps a local draft only (not sent): {restaurant_id, role_key, display_name, display_name_ar, permissions}', d.drafts && d.drafts.length === 1 && JSON.stringify(d.drafts[0]) === JSON.stringify({ restaurant_id: 'kilo-jeddah', role_key: 'floor_lead', display_name: 'Floor lead', display_name_ar: 'قائد الصالة', permissions: ['bookings.view', 'bookings.manage', 'floor.seat', 'floor.move'] }) && /Nothing was sent/.test(d.toast), JSON.stringify(d));
  ok('5 the new role appears in the list as a custom draft, with its Arabic name and permission count', /Floor lead/.test(d.row) && /قائد الصالة/.test(d.row) && /draft/.test(d.row) && /4 permissions/.test(d.row), d.row);
  await p.click('#btn-new-role'); await p.fill('#rf-name', 'floor lead'); await p.check('#rf-p-bookings-view'); await p.click('#rf-save'); await p.waitForTimeout(20);
  ok('5 duplicate role name refused (EN + AR)', /already exists/.test(await p.textContent('#rf-name-err')) && /يوجد دور/.test(await p.textContent('#rf-name-err')));
  await p.click('.xbtn');
  // edit keeps the key and pre-ticks
  await p.click('[data-role=floor_lead] [data-act=edit-role]'); await p.waitForTimeout(30);
  ok('6 edit opens with the saved name and ticks', (await p.inputValue('#rf-name')) === 'Floor lead' && await p.isChecked('#rf-p-floor-move') && !(await p.isChecked('#rf-p-reports-view')));
  await p.uncheck('#rf-p-floor-move'); await p.click('#rf-save'); await p.waitForTimeout(40);
  const ed = await p.evaluate(() => window.__T.S.roleDrafts.slice(-1)[0]);
  ok('6 edit saves under the same role_key with the new ticks', ed.role_key === 'floor_lead' && ed.permissions.join() === 'bookings.view,bookings.manage,floor.seat', JSON.stringify(ed));
  // the custom role is offered in the staff form
  await p.evaluate(() => window.__T.staffForm()); await p.waitForTimeout(40);
  ok('6 the new role is offered in "Add staff member"', /Floor lead/.test(await p.textContent('#sf-roles'))); await p.click('.xbtn');
  // assign
  await p.click('[data-role=floor_lead] [data-act=assign-role]'); await p.waitForTimeout(30);
  await p.click('#ra-save'); await p.waitForTimeout(20);
  ok('7 assign without picking a staff member is refused (EN + AR)', /Choose a staff member/.test(await p.textContent('#ra-err')) && /اختر موظفًا/.test(await p.textContent('#ra-err')));
  ok('7 the picker shows each staff member\'s current role', /Fatima Hassan/.test(await p.textContent('#ra-staff')) && /Now: Host/.test(await p.textContent('#ra-staff')));
  await p.check('#ra-st-1'); await p.click('#ra-save'); await p.waitForTimeout(40);
  const as = await p.evaluate(() => ({ d: window.__T.S.assignDrafts, team: window.__T.RESTS['kilo-jeddah'].team[0].role_key }));
  ok('7 assign keeps a local draft {restaurant_id, staff_id, role_key} (not sent)', as.d && JSON.stringify(as.d[0]) === JSON.stringify({ restaurant_id: 'kilo-jeddah', staff_id: 'st-1', role_key: 'floor_lead' }) && as.team === 'floor_lead', JSON.stringify(as));
  // gating
  await p.evaluate(() => window.__T.setPerms(['staff.assign', 'bookings.manage']));
  ok('8 without roles.manage (e.g. a manager) the panel is not shown and the editor will not open', !(await p.$('#roles-panel')) && !(await p.evaluate(() => { window.__T.roleEditor(null); return !!document.getElementById('rf-name'); })));
  await p.evaluate(() => window.__T.setPerms(['roles.manage']));
  ok('8 the owner sees it again', !!(await p.$('#roles-panel')));
  // markup safety
  await p.click('#btn-new-role'); await p.fill('#rf-name', '<img src=x onerror=window.__x=1>'); await p.check('#rf-p-bookings-view'); await p.click('#rf-save'); await p.waitForTimeout(40);
  ok('8 markup in a role name is shown as text, never rendered', !(await p.evaluate(() => window.__x)) && !(await p.$('#roles-panel img')));
  // phone width
  const m = await open({ width: 390, height: 844 });
  await m.evaluate(() => window.__T.roleEditor(null)); await m.waitForTimeout(60);
  const lay = await m.evaluate(() => ({ ov: document.documentElement.scrollWidth - innerWidth, small: [...document.querySelectorAll('#overlay button, #overlay input.form-input, #overlay label.perm-item')].filter(e => e.getBoundingClientRect().height < 36).map(e => e.id || e.dataset.perm || e.tagName) }));
  ok('9 phone width (390px): no horizontal overflow; rows are touch-sized', lay.ov <= 1 && lay.small.length === 0, JSON.stringify(lay));
  await m.screenshot({ path: path.join(__dirname, 'roles-editor-mobile.png') });
  const q = await open({ width: 1280, height: 1100 }); await q.evaluate(() => window.__T.roleEditor(null)); await q.check('#rf-p-bookings-view'); await q.check('#rf-p-floor-seat'); await q.waitForTimeout(30); await q.screenshot({ path: path.join(__dirname, 'roles-editor.png') });
  ok('0 no JS errors', !errs.length, errs[0]);
  await b.close(); console.log('FAILS: ' + res.filter(x => !x).length + ' / ' + res.length);
})();
