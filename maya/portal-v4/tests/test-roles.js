// Roles & permissions (owner) — built to Idris's contract on main 251ab05, not wired.
// Catalogue from public.permission_keys at runtime (21 keys: 16 tickable, 5 restricted), app labels EN + AR by key,
// create_role / set_role_permissions / rename_role / delete_role / assign_staff_role, role-in-use delete flow, owner-gated.
// usage: PAGE=../index.html node tests/test-roles.js
const { chromium } = require('playwright'); const fs = require('fs'); const path = require('path');
const FILE = path.join(__dirname, process.env.PAGE || 'portal-v4.html');
const res = []; const ok = (n, c, d) => { res.push(!!c); console.log((c ? 'PASS ' : 'FAIL ') + n + (c ? '' : ' — ' + (d || ''))); };
const TICKABLE = ['waitlist.reveal_table_ready', 'covers.override_cap', 'covers.view_exceptions', 'approvals.grant', 'billing.comps', 'billing.deposits', 'billing.view_invoices', 'guests.unblock', 'floor.undo_others_seat', 'floor.manage_tables', 'tags.remove_system', 'settings.manage', 'reviews.respond', 'integrations.view', 'staff.view', 'staff.assign'];
const RESTRICTED = ['contact.reveal_full', 'health.read_slip_records', 'health.delete_allergy_data', 'audit.read_activity', 'roles.manage'];
(async () => {
  const b = await chromium.launch(); const errs = [];
  async function open(vw) {
    const p = await (await b.newContext({ viewport: vw })).newPage(); p.on('pageerror', e => errs.push(e.message));
    let html = fs.readFileSync(FILE, 'utf8'); const k = html.lastIndexOf('})();');
    html = html.slice(0, k) + 'window.__T={setPerms:function(a){PORTAL_PERMS=a;syncStaffEntry()},setLive:function(x){ROLES_RPC_LIVE=x},S:S,RESTS:RESTS,PortalRolesAPI:PortalRolesAPI,roleValidate:roleValidate,roleKeyFrom:roleKeyFrom,roleEditor:roleEditor,loadCatalogue:loadCatalogue,staffForm:staffForm};\n' + html.slice(k);
    await p.route('file://' + FILE, r => r.fulfill({ contentType: 'text/html', body: html })); await p.route(/fonts|google/, r => r.abort());
    await p.route(/tablevue-core\.js|qrcode\.js/, r => r.fulfill({ contentType: 'text/javascript', body: fs.readFileSync(path.join(path.dirname(FILE), r.request().url().split('/').pop())) }));
    await p.goto('file://' + FILE); await p.waitForTimeout(300); return p;
  }
  const close = p => p.evaluate(() => { const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); });
  const p = await open({ width: 1280, height: 1000 });
  await p.click('.nav-item[data-screen=settings]'); await p.waitForTimeout(60);
  ok('1 owner sees "Roles & permissions" with built-in Manager and Host (EN + AR), not editable or deletable', await p.isVisible('#roles-panel') && /مدير/.test(await p.textContent('#roles-panel')) && !(await p.$('[data-role=manager] [data-act=edit-role]')) && !(await p.$('[data-role=host] [data-act=delete-role]')));
  await p.click('#btn-new-role'); await p.waitForTimeout(60);
  const cat = await p.evaluate(() => ({ all: [...document.querySelectorAll('#rf-perms .perm-item')].map(l => l.dataset.perm), locked: [...document.querySelectorAll('#rf-perms .perm-item.locked')].map(l => l.dataset.perm),
    groups: [...document.querySelectorAll('#rf-perms fieldset')].map(f => f.dataset.group), bil: [...document.querySelectorAll('#rf-perms .perm-item')].every(l => /[\u0600-\u06FF]/.test(l.textContent) && /[A-Za-z]/.test(l.textContent)) }));
  ok('2 catalogue: all 21 keys from permission_keys, 16 tickable + 5 restricted, exactly Idris\'s keys', cat.all.length === 21 && TICKABLE.every(k => cat.all.includes(k)) && RESTRICTED.every(k => cat.locked.includes(k)) && cat.locked.length === 5, JSON.stringify(cat));
  ok('2 grouped as Idris gave them (Bookings and covers, Floor, Guests, Billing, Settings and integrations, Staff, Restricted); every label EN + AR', cat.groups.join() === 'bookings,floor,guests,billing,settings,staff,restricted' && cat.bil, JSON.stringify(cat.groups));
  const lock = await p.evaluate(() => { const L = [...document.querySelectorAll('#rf-perms .perm-item.locked')]; return { dis: L.every(l => l.querySelector('input').disabled), grey: L.every(l => parseFloat(getComputedStyle(l).opacity) < 1),
    note: L.every(l => { const i = l.querySelector('input'); const d = document.getElementById(i.getAttribute('aria-describedby')); return d && /🔒/.test(d.textContent) && /[\u0600-\u06FF]/.test(d.textContent); }),
    owner: /Only the owner holds this/.test(document.querySelector('[data-perm="roles.manage"]').textContent), mgr: /Only the Manager role holds this/.test(document.querySelector('[data-perm="contact.reveal_full"]').textContent) }; });
  ok('3 restricted rows are greyed out, can\'t be ticked, with a note (EN + AR) linked by aria-describedby; roles.manage says owner only', lock.dis && lock.grey && lock.note && lock.owner && lock.mgr, JSON.stringify(lock));
  ok('3 staff.assign is tickable and has the hint "can\'t hand out the Manager role, or any role with permissions they don\'t have" (EN + AR)', await p.evaluate(() => { const l = document.querySelector('[data-perm="staff.assign"]'); return !l.querySelector('input').disabled && /can’t hand out the Manager role/.test(l.textContent) && /لا يستطيع حاملها/.test(l.textContent); }));
  const kv = await p.evaluate(() => { const f = window.__T.roleKeyFrom; return [f('Floor lead'), f('Head Waiter (Night)'), f('2nd shift'), f('قائد الصالة'), f('x'.repeat(50)).length]; });
  ok('4 role key generated from the name matches ^[a-z][a-z0-9_]{1,31}$ (Arabic-only names give no key)', kv[0] === 'floor_lead' && kv[1] === 'head_waiter_night' && kv[2] === 'r_2nd_shift' && kv[3] === '' && kv[4] === 32, JSON.stringify(kv));
  await p.fill('#rf-name', 'Floor lead'); await p.waitForTimeout(10);
  ok('4 the generated Role ID is shown under the name', /Role ID: floor_lead/.test(await p.textContent('#rf-key')));
  await p.fill('#rf-name', ''); await p.click('#rf-save'); await p.waitForTimeout(30);
  const e1 = await p.evaluate(() => ({ n: document.getElementById('rf-name-err').textContent, pm: document.getElementById('rf-perms-err').textContent, f: document.activeElement.id }));
  ok('5 empty save: name and "tick at least one" in EN + AR, focus on name', /Enter a role name/.test(e1.n) && /أدخل اسم الدور/.test(e1.n) && /at least one/.test(e1.pm) && /صلاحية واحدة/.test(e1.pm) && e1.f === 'rf-name', JSON.stringify(e1));
  const vv = await p.evaluate(() => { const f = window.__T.roleValidate, H = [{ role_key: 'host', is_system: true }]; return { res: f({ name: 'Manager', perms: ['staff.view'] }, H).errors.name, ar: f({ name: 'قائد', perms: ['staff.view'] }, H).errors.name, dup: f({ name: 'host', perms: ['staff.view'] }, H).errors.name, restr: f({ name: 'X lead', perms: ['staff.view', 'roles.manage'] }, H).errors.perms, unk: f({ name: 'X lead', perms: ['nope', 'staff.view'] }, H).perms }; });
  ok('5 reserved names, Arabic-only names (no valid key), restricted keys refused; unknown keys dropped', vv.res === 'reserved_role_label' && vv.ar === 'key_invalid' && vv.dup === 'reserved_role_label' && vv.restr === 'restricted_permission' && vv.unk.join() === 'staff.view', JSON.stringify(vv));
  const ex = await p.evaluate(() => { const f = window.__T.roleValidate, H = [{ role_key: 'host', is_system: true }], e = n => f({ name: n, perms: ['staff.view'] }, H).errors.name || 'ok';
    return { gm: e('General Manager'), co: e('Co-owner'), hostess: e('Hostess'), admins: e('Admin team'), mgr: e('  MANAGER '), owner: e('Owner'), plat: e('platform') }; });
  ok('5 exact matching only (Umair, Option 1): "General Manager", "Co-owner", "Hostess", "Admin team" allowed; exact owner/manager/host/admin/platform refused (any case/spacing)',
    ex.gm === 'ok' && ex.co === 'ok' && ex.hostess === 'ok' && ex.admins === 'ok' && ex.mgr === 'reserved_role_label' && ex.owner === 'reserved_role_label' && ex.plat === 'reserved_role_label', JSON.stringify(ex));
  // create
  await p.fill('#rf-name', 'Floor lead'); for (const k of ['floor-manage_tables', 'floor-undo_others_seat', 'staff-view']) await p.check('#rf-p-' + k);
  await p.click('#rf-save'); await p.waitForTimeout(50);
  const c1 = await p.evaluate(() => window.__T.S.roleDrafts.slice(-1)[0]);
  ok('6 create sends create_role(p_restaurant_id, p_role_key, p_display_name, p_permissions) as a local draft', c1 && c1.fn === 'create_role' && JSON.stringify(c1.args) === JSON.stringify({ p_restaurant_id: 'kilo-jeddah', p_role_key: 'floor_lead', p_display_name: 'Floor lead', p_permissions: ['floor.manage_tables', 'floor.undo_others_seat', 'staff.view'] }), JSON.stringify(c1));
  ok('6 the role appears in the list as a draft and in "Add staff member"', /Floor lead/.test(await p.textContent('[data-role=floor_lead]')) && /draft/.test(await p.textContent('[data-role=floor_lead]')) && await p.evaluate(() => { window.__T.staffForm(); return new Promise(r => setTimeout(() => r(/Floor lead/.test(document.getElementById('sf-roles').textContent)), 40)); }));
  await close(p);
  // edit = full replace + rename
  await p.click('[data-role=floor_lead] [data-act=edit-role]'); await p.waitForTimeout(60);
  ok('7 edit opens with the saved ticks and a fixed Role ID', await p.isChecked('#rf-p-staff-view') && !(await p.isChecked('#rf-p-billing-comps')) && /floor_lead \(fixed\)/.test(await p.textContent('#rf-key')));
  await p.uncheck('#rf-p-staff-view'); await p.check('#rf-p-billing-comps'); await p.fill('#rf-name', 'Floor captain'); await p.click('#rf-save'); await p.waitForTimeout(60);
  const c2 = await p.evaluate(() => window.__T.S.roleDrafts.slice(-2));
  ok('7 edit sends set_role_permissions with the FULL ticked set, then rename_role (same key)', c2[0].fn === 'set_role_permissions' && c2[0].args.p_role_key === 'floor_lead' && c2[0].args.p_permissions.join() === 'floor.manage_tables,floor.undo_others_seat,billing.comps' && c2[1].fn === 'rename_role' && c2[1].args.p_display_name === 'Floor captain', JSON.stringify(c2));
  ok('7 restricted keys are never sent', await p.evaluate(() => window.__T.S.roleDrafts.every(d => !(d.args.p_permissions || []).some(k => ['contact.reveal_full', 'health.read_slip_records', 'health.delete_allergy_data', 'audit.read_activity', 'roles.manage'].includes(k)))));
  // assign
  await p.click('[data-role=floor_lead] [data-act=assign-role]'); await p.waitForTimeout(30); await p.click('#ra-save'); await p.waitForTimeout(20);
  ok('8 assign without a staff member refused (EN + AR)', /Choose a staff member/.test(await p.textContent('#ra-err')) && /اختر موظفًا/.test(await p.textContent('#ra-err')));
  await p.check('#ra-st-1'); await p.click('#ra-save'); await p.waitForTimeout(40);
  const a1 = await p.evaluate(() => window.__T.S.roleDrafts.slice(-1)[0]);
  ok('8 assign sends assign_staff_role(p_staff_id, p_restaurant_id, p_role_key)', a1.fn === 'assign_staff_role' && JSON.stringify(a1.args) === JSON.stringify({ p_staff_id: 'st-1', p_restaurant_id: 'kilo-jeddah', p_role_key: 'floor_lead' }), JSON.stringify(a1));
  ok('8 the list shows how many staff hold each role', /1 staff/.test(await p.textContent('[data-role=floor_lead]')));
  await p.click('[data-role=floor_lead] [data-act=edit-role]'); await p.waitForTimeout(40);
  ok('8 editing a role in use says how many hold it and that changes apply next time (EN + AR)', /1 staff have this role/.test(await p.textContent('#rf-inuse')) && /موظف يحملون/.test(await p.textContent('#rf-inuse'))); await close(p);
  // delete in use → move then delete
  await p.click('[data-role=floor_lead] [data-act=delete-role]'); await p.waitForTimeout(30);
  ok('9 deleting a role in use shows "N staff have this role" with a picker per person (EN + AR)', /1 staff have this role/.test(await p.textContent('#rd-count')) && /اختر دورًا جديدًا/.test(await p.textContent('#rd-count')) && !!(await p.$('#rd-st-1')));
  await p.click('#rd-go'); await p.waitForTimeout(20);
  ok('9 delete is refused until everyone has a new role', /Choose a new role for each person/.test(await p.textContent('#rd-err')) && /اختر دورًا جديدًا لكل شخص/.test(await p.textContent('#rd-err')));
  await p.selectOption('#rd-st-1', 'host'); await p.click('#rd-go'); await p.waitForTimeout(60);
  const d1 = await p.evaluate(() => ({ last: window.__T.S.roleDrafts.slice(-2), gone: !document.querySelector('[data-role=floor_lead]'), who: window.__T.RESTS['kilo-jeddah'].team[0].role_key }));
  ok('9 then assign_staff_role to the new role, then delete_role', d1.last[0].fn === 'assign_staff_role' && d1.last[0].args.p_role_key === 'host' && d1.last[1].fn === 'delete_role' && d1.last[1].args.p_role_key === 'floor_lead' && d1.gone && d1.who === 'host', JSON.stringify(d1));
  // live path + server errors mapped EN/AR
  async function liveCreate(err) {
    await close(p);
    await p.evaluate(e => { window.TV_SUPABASE = { rpc: () => Promise.resolve({ data: null, error: e }) }; window.__T.setLive(true); window.__T.PortalRolesAPI.listPermissionKeys = (o => () => o())(window.__T.PortalRolesAPI.listPermissionKeys); }, err);
    await p.evaluate(() => { window.__T.setLive(false); window.__T.roleEditor(null); }); await p.waitForTimeout(50); await p.evaluate(() => window.__T.setLive(true));
    await p.fill('#rf-name', 'Bar lead'); await p.check('#rf-p-staff-view'); await p.click('#rf-save'); await p.waitForTimeout(50);
  }
  const map = [[{ code: '23505', message: 'duplicate key' }, 'rf-name-err', /already exists/, /يوجد دور/], [{ code: '22023', message: 'reserved_role_key' }, 'rf-name-err', /reserved/, /محجوز/], [{ code: '42501', message: 'restricted_permission' }, 'rf-perms-err', /restricted permission/, /صلاحية مقيّدة/],
    [{ code: '22023', message: 'unknown_permission' }, 'rf-perms-err', /no longer exists/, /لم تعد موجودة/], [{ code: '42501', message: 'roles_owner_only' }, 'rf-summary', /Only the owner/, /للمالك فقط/], [{ code: 'XX', message: 'boom' }, 'rf-summary', /Nothing was saved/, /لم يُحفظ شيء/]];
  const got = [];
  for (const [e, el, en, ar] of map) { await liveCreate(e); const t = await p.textContent('#' + el); got.push(e.message + ':' + (en.test(t) && ar.test(t))); }
  ok('10 live path: server errors map to the right field / summary in EN + AR (23505, reserved_role_key, restricted_permission, unknown_permission, roles_owner_only, unknown)', got.every(x => /true$/.test(x)), got.join(' '));
  await p.evaluate(() => { window.__T.setLive(false); window.TV_SUPABASE = null; }); await close(p);
  const lv = await p.evaluate(async () => { const calls = []; window.TV_SUPABASE = { from: t => ({ select: c => { calls.push([t, c]); return Promise.resolve({ data: [{ key: 'staff.view', restricted: false, description: 'x' }, { key: 'new.key', restricted: false, description: 'A new thing' }], error: null }); } }) };
    window.__T.setLive(true); const rows = await window.__T.loadCatalogue(); window.__T.setLive(false); window.TV_SUPABASE = null; return { calls, n: rows.length }; });
  ok('10 live catalogue = select key,restricted,description from permission_keys', lv.calls[0][0] === 'permission_keys' && lv.calls[0][1] === 'key,restricted,description' && lv.n === 2, JSON.stringify(lv));
  await p.evaluate(() => { window.__T.PortalRolesAPI.listPermissionKeys = () => Promise.resolve([{ key: 'staff.view', restricted: false }, { key: 'brand.new_key', restricted: false, description: 'Brand new permission' }]); window.__T.roleEditor(null); }); await p.waitForTimeout(40);
  ok('10 a key the app has no label for still shows (server description) under "Other"', /Brand new permission/.test(await p.textContent('[data-group=other]')));
  await close(p);
  await p.evaluate(() => { window.__T.PortalRolesAPI.listPermissionKeys = () => Promise.reject(new Error('x')); window.__T.roleEditor(null); }); await p.waitForTimeout(40);
  ok('10 catalogue fails to load: error (EN + AR) with Try again; Save disabled', await p.isVisible('#rf-retry') && /تعذّر/.test(await p.textContent('#rf-perms')) && await p.isDisabled('#rf-save'));
  await close(p);
  // gating + safety
  await p.evaluate(() => window.__T.setPerms(['staff.assign', 'staff.view']));
  ok('11 without roles.manage (a manager) the panel is not shown and the editor will not open', !(await p.$('#roles-panel')) && !(await p.evaluate(() => { window.__T.roleEditor(null); return !!document.getElementById('rf-name'); })));
  await p.evaluate(() => window.__T.setPerms(['roles.manage']));
  ok('11 the owner sees it again', !!(await p.$('#roles-panel')));
  // phone width
  const m = await open({ width: 390, height: 844 });
  await m.evaluate(() => window.__T.roleEditor(null)); await m.waitForTimeout(60);
  const lay = await m.evaluate(() => ({ ov: document.documentElement.scrollWidth - innerWidth, small: [...document.querySelectorAll('#overlay button, #overlay input.form-input, #overlay label.perm-item')].filter(e => e.getBoundingClientRect().height < 36).map(e => e.id || e.dataset.perm) }));
  ok('12 phone width (390px): no horizontal overflow; rows are touch-sized', lay.ov <= 1 && lay.small.length === 0, JSON.stringify(lay));
  await m.screenshot({ path: path.join(__dirname, 'roles-editor-mobile.png') });
  const q = await open({ width: 1280, height: 1400 }); await q.evaluate(() => window.__T.roleEditor(null)); await q.waitForTimeout(50); await q.fill('#rf-name', 'Floor lead'); await q.check('#rf-p-staff-view'); await q.check('#rf-p-staff-assign'); await q.screenshot({ path: path.join(__dirname, 'roles-editor.png') });
  ok('0 no JS errors', !errs.length, errs[0]);
  await b.close(); console.log('FAILS: ' + res.filter(x => !x).length + ' / ' + res.length);
})();
