// SUPERSEDED by test-server-flow.js (server-aligned build). Kept for the pre-RPC build in git history; steps 4–6 now behave differently by design (combined tables, undo reason).
// Scan → arrive → seat flow (Umair 28 Nov, steps 1–8) on the patched iPad host.
const { chromium } = require('playwright'); const fs = require('fs'); const path = require('path');
const FILE = path.resolve(process.argv[2] || 'work.html');
(async () => {
  let html = fs.readFileSync(FILE, 'utf8'); const k = html.lastIndexOf('})();\n</script>');
  html = html.slice(0, k) + 'window.__T={S:S,tbl:tbl,seatFit:seatFit,HostAPI:HostAPI,TODAY:TODAY,render:render};\n' + html.slice(k);
  const b = await chromium.launch(); const res = []; const ok = (n, c, d) => { res.push(c); console.log((c ? 'PASS ' : 'FAIL ') + n + (d && !c ? ' — ' + d : '')); };
  const ctx = await b.newContext({ viewport: { width: 1180, height: 820 } }); const p = await ctx.newPage(); const errs = [];
  p.on('pageerror', e => errs.push(e.message)); p.on('dialog', d => { errs.push('dialog'); d.dismiss(); });
  await p.clock.install({ time: new Date('2026-11-28T17:00:00Z') });
  await p.route(/fonts\./, r => r.abort()); await p.route('file://' + FILE, r => r.fulfill({ contentType: 'text/html', body: html }));
  await p.goto('file://' + FILE); await p.waitForTimeout(300);
  // pick a confirmed guest of today with tags, give it a code and an occasion + allergy request
  const g = await p.evaluate(() => { const { S, TODAY, render } = __T; const r = S.res.filter(x => x.date === TODAY && x.status === 'confirmed').sort((a, b) => b.party - a.party)[0];
    r.token = 'SEATTEST1'; if (r.tags.indexOf('Birthday') < 0) r.tags.push('Birthday'); render(true); return { id: r.id, name: r.name, party: r.party, tables: r.tables.slice() }; });
  // 1
  ok('1 top bar has no Scan QR', await p.locator('#topbar button', { hasText: 'Scan QR' }).count() === 0);
  const qs = await p.evaluate(() => { const a = document.getElementById('q-scan'), w = [...document.querySelectorAll('.qscan .btn')].pop(); const ra = a.getBoundingClientRect(), q = document.getElementById('queue').getBoundingClientRect(); return { scanW: ra.width, qW: q.width, h: ra.height, walk: w.textContent }; });
  ok('1 Scan QR in queue header next to + Walk-in, wide, ≥44px', qs.walk === '+ Walk-in' && qs.scanW > qs.qW * 0.45 && qs.h >= 44, JSON.stringify(qs));
  // 2
  await p.click('#q-scan'); await p.fill('#overlay input[aria-label="Guest code"]', 'seattest1'); await p.keyboard.press('Enter'); await p.waitForTimeout(150);
  const sheet = await p.locator('#overlay .modal').textContent();
  ok('2 good scan opens guest sheet with name/party/time/status/occasion/notes', sheet.includes(g.name) && sheet.includes(g.party + ' guests') && /Status/.test(sheet) && /Birthday/.test(sheet) && /Notes/.test(sheet));
  ok('2 scan alone does not change status', await p.evaluate(id => __T.S.res.find(r => r.id === id).status, g.id) === 'confirmed');
  ok('2 sheet buttons: Close + Mark arrived (primary)', await p.locator('#overlay .mft .btn').count() === 2 && await p.locator('#gs-arrive.p').count() === 1);
  // 3
  await p.click('#gs-arrive'); await p.waitForTimeout(150);
  ok('3 status → arrived', await p.evaluate(id => __T.S.res.find(r => r.id === id).status, g.id) === 'arrived');
  const onTab = await p.locator('.qtab.on').textContent();
  ok('3 guest in Arrived tab (active)', /^Arrived \d+$/.test(onTab.trim()) && (await p.locator('#queue .qlist').textContent()).includes(g.name), onTab);
  ok('3 undo bar shown', await p.locator('#undo.on').isVisible() && /arrived/.test(await p.textContent('#undo')));
  // 4
  const banner = await p.locator('.seatbar').textContent();
  ok('4 banner "Tap a green table for <guest> (<party>)"', banner.includes('Tap a green table for ' + g.name + ' (' + g.party + ')'), banner);
  const fit = await p.evaluate(id => { const { S, seatFit } = __T; const r = S.res.find(x => x.id === id); return S.tables.filter(t => (t.kind || 'table') === 'table' && (t.floor || 'ground') === S.curFloor).map(t => ({ id: t.id, ok: seatFit(t, r).ok, why: seatFit(t, r).why, seats: t.seats })); }, g.id);
  const dom = await p.evaluate(() => [...document.querySelectorAll('svg.fsvg g.tbl')].map(g => ({ op: g.getAttribute('opacity'), lab: g.getAttribute('aria-label') })));
  const green = fit.filter(f => f.ok), small = fit.find(f => !f.ok && /too small/.test(f.why));
  ok('4 green = exactly the tables that fit; others dimmed', dom.length === fit.length && fit.every((f, i) => (dom[i].op === '1') === f.ok), green.length + ' green of ' + fit.length);
  ok('4 there is at least one green and one too-small table to test', green.length > 0 && !!small);
  // tap a too-small table
  const idx = t => fit.findIndex(f => f.id === t);
  await p.locator('svg.fsvg g.tbl').nth(idx(small.id)).click(); await p.waitForTimeout(100);
  ok('4 dimmed tap explains "Seats N, too small for party of M" and does not seat', (await p.locator('.seatbar').textContent()).includes('Seats ' + small.seats + ', too small for party of ' + g.party) && await p.evaluate(id => __T.S.res.find(r => r.id === id).status, g.id) === 'arrived');
  // 5
  const gt = green[0].id; await p.locator('svg.fsvg g.tbl').nth(idx(gt)).click(); await p.waitForTimeout(100);
  ok('5 confirm strip "Seat <guest> (<party>) at <table>?"', (await p.locator('.seatbar').textContent()).includes('Seat ' + g.name + ' (' + g.party + ') at ' + gt + '?'));
  await p.click('.seatbar button:has-text("Choose another")');
  ok('5 Choose another returns to picking', (await p.locator('.seatbar').textContent()).includes('Tap a green table'));
  await p.locator('svg.fsvg g.tbl').nth(idx(gt)).click(); await p.click('#seat-go'); await p.waitForTimeout(150);
  // 6
  const after = await p.evaluate(id => { const r = __T.S.res.find(x => x.id === id); return { st: r.status, tables: r.tables }; }, g.id);
  ok('6 seated at chosen table', after.st === 'seated' && after.tables.join() === gt, JSON.stringify(after));
  await p.click('#rail .rl[aria-label="Floor"]').catch(() => {}); await p.waitForTimeout(100);
  const tableTxt = await p.evaluate(gt => { const g = [...document.querySelectorAll('svg.fsvg g.tbl')].find(x => (x.getAttribute('aria-label') || '').startsWith('Table ' + gt + ',')); return g ? g.textContent : ''; }, gt);
  ok('6 table shows guest first name + seated time', tableTxt.includes(g.name.split(' ')[0].slice(0, 8)) && /\d/.test(tableTxt), tableTxt);
  ok('8 table keeps occasion marker (♦) visible', tableTxt.includes('♦'));
  ok('6 guest in Seated tab', /Seated/.test(await p.locator('.qtab.on').textContent()) && (await p.locator('#queue .qlist').textContent()).includes(g.name));
  await p.click('#undo button'); await p.waitForTimeout(150);
  const un = await p.evaluate(id => { const r = __T.S.res.find(x => x.id === id); return { st: r.status, tables: r.tables }; }, g.id);
  ok('6 Undo seat → back to Arrived, table assignment restored', un.st === 'arrived' && un.tables.join() === g.tables.join() && /Arrived/.test(await p.locator('.qtab.on').textContent()), JSON.stringify(un));
  // undo window
  await p.locator('svg.fsvg g.tbl').nth(idx(gt)).click(); await p.click('#seat-go'); await p.clock.fastForward(8100); await p.waitForTimeout(50);
  ok('3/6 undo bar disappears after 8 s', !(await p.locator('#undo.on').count()));
  // undo arrival on another guest (real UI path: Upcoming → Mark arrived → Undo)
  await p.click('.qtab:has-text("Upcoming")'); await p.waitForTimeout(50);
  const card = p.locator('#queue .qi').filter({ has: p.locator('button.p', { hasText: 'Mark arrived' }) }).first();
  const g2name = (await card.locator('.qname').textContent()).trim();
  await card.locator('button.p').click(); await p.waitForTimeout(100);
  const mid = await p.evaluate(n => __T.S.res.find(r => r.name === n && r.date === __T.TODAY).status, g2name);
  await p.click('#undo button'); await p.waitForTimeout(100);
  const end = await p.evaluate(n => __T.S.res.find(r => r.name === n && r.date === __T.TODAY).status, g2name);
  ok('3 Undo arrival → back to confirmed, seat mode closed', mid === 'arrived' && end === 'confirmed' && await p.locator('.seatbar').count() === 0, mid + '→' + end);
  // server-rule stubs
  const rules = await p.evaluate(() => { const { S, HostAPI, TODAY } = __T; const out = []; const r = S.res.find(x => x.status === 'booked' || x.status === 'seated');
    return HostAPI.markArrived(Object.assign({}, r, { status: 'booked', date: TODAY, log: [] })).then(() => 'allowed', e => e.message); });
  ok('3 server rule: only confirmed can be marked arrived', /Only a confirmed/.test(rules), rules);
  // 7
  await p.click('.qtab:has-text("Upcoming")'); await p.waitForTimeout(50);
  const cards = await p.evaluate(() => [...document.querySelectorAll('#queue .qi')].map(c => c.querySelectorAll('.qact .btn.p').length));
  ok('7 one primary action per queue card', cards.length > 0 && cards.every(n => n <= 1), cards.join(','));
  const more = p.locator('#queue .qi button[aria-label^="More actions"]').first(); await more.click(); await p.waitForTimeout(50);
  const menu = await p.locator('#queue .qmenu').first().textContent();
  ok('7 ⋯ menu holds Message + Edit (No-show when late), aria-expanded', /Message/.test(menu) && /Edit/.test(menu) && await p.locator('#queue .qi button[aria-expanded="true"]').count() === 1, menu);
  // a11y
  await p.click('#rail .rl[aria-label="Floor"]'); await p.waitForTimeout(80);
  ok('a11y floor tables keyboard-focusable with labels', await p.evaluate(() => { const g = [...document.querySelectorAll('svg.fsvg g.tbl')]; return g.length > 0 && g.every(x => x.getAttribute('tabindex') === '0' && /^Table /.test(x.getAttribute('aria-label') || '')); }));
  ok('0 JS errors', !errs.length, errs[0]);
  await b.close(); console.log('FAILS: ' + res.filter(x => !x).length + ' / ' + res.length);
})();
