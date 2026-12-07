const { chromium } = require('playwright'); const fs = require('fs'); const path = require('path');
const FILE = path.resolve(process.argv[2]);
(async () => {
  const src = fs.readFileSync(FILE, 'utf8'); const k = src.lastIndexOf('})();\n</script>');
  const html = src.slice(0, k) + 'window.__T={S:S,openRes:openRes,render:render,reqFlagOpen:reqFlagOpen,applyStatus:applyStatus,TODAY:TODAY,HostAPI:HostAPI};\n' + src.slice(k);
  const b = await chromium.launch(); const res = []; const ok = (n, c, d) => { res.push(c); console.log((c ? 'PASS ' : 'FAIL ') + n + (d && !c ? ' — ' + String(d).slice(0, 260) : '')); };
  const p = await (await b.newContext({ viewport: { width: 1180, height: 820 } })).newPage(); const errs = [];
  p.on('pageerror', e => errs.push(e.message)); p.on('dialog', d => d.dismiss());
  await p.clock.install({ time: new Date('2026-11-28T17:00:00Z') });
  await p.route(/fonts\./, r => r.abort()); await p.route('file://' + FILE, r => r.fulfill({ contentType: 'text/html', body: html }));
  await p.goto('file://' + FILE); await p.waitForTimeout(300);
  const pick = st => p.evaluate(st => { const { S, TODAY } = __T; const r = S.res.find(x => x.date === TODAY && x.status === st && !(x.health || []).length && x.tables.length && !x.__used);
    if (!r) return null; r.__used = 1; r.request = 'Severe peanut allergy'; r.reqResolution = null; return r.id; }, st);
  const close = () => p.evaluate(() => { const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); });
  for (const st of ['confirmed', 'booked']) {
    const id = await pick(st); if (!id) { ok('G-' + st + ' setup: a ' + st + ' booking with a table exists', false, 'none'); continue; }
    await p.evaluate(id => __T.openRes(id), id); await p.waitForTimeout(80);
    const flagged = await p.evaluate(id => __T.reqFlagOpen(__T.S.res.find(x => x.id === id)), id);
    const btn = p.locator('#drawer .steps .step', { hasText: /^Seated$/ });
    if (await btn.count()) { await btn.first().click({ timeout: 1500 }).catch(() => {}); await p.waitForTimeout(100); }
    const after = await p.evaluate(id => { const r = __T.S.res.find(x => x.id === id); return { status: r.status, resolution: r.reqResolution, gate: !!document.getElementById('rf-move') }; }, id);
    ok('G-' + st + ' drawer "Seated" step on a flagged ' + st + ' booking does not seat it without the flag choice', !(after.status === 'seated' && !after.resolution) || after.gate, JSON.stringify({ flagged, ...after }));
    ok('G-' + st + ' drawer "Seated" step does not skip arrival (server contract: seat only after arrival via seat_reservation)', after.status !== 'seated', JSON.stringify(after));
    await close(); await p.evaluate(() => { __T.S.seatFor = null; __T.render(true); });
  }
  // A3 Move → cancel the form: flag stays open, not resolved
  const id3 = await p.evaluate(() => { const { S, TODAY } = __T; const r = S.res.find(x => x.date === TODAY && x.status === 'confirmed' && !x.__used && !(x.health || []).length); r.__used = 1; r.request = 'Coeliac'; r.reqResolution = null; __T.applyStatus(r, 'arrived'); r.arrived = r.party; return r.id; });
  await p.evaluate(id => __T.openRes(id), id3); await p.waitForTimeout(80);
  await p.locator('#al-move button', { hasText: 'Move to the allergy panel' }).click(); await p.waitForTimeout(80);
  await p.locator('#overlay button', { hasText: /^Cancel$/ }).first().click().catch(() => close()); await p.waitForTimeout(60);
  ok('A3 Move then Cancel leaves the flag open (not resolved as moved)', await p.evaluate(id => __T.reqFlagOpen(__T.S.res.find(x => x.id === id)), id3));
  // A4 Move then save without a seat entry → not "moved"
  await p.evaluate(id => __T.openRes(id), id3); await p.waitForTimeout(80);
  await p.locator('#al-move button', { hasText: 'Move to the allergy panel' }).click(); await p.waitForTimeout(80);
  await p.click('#overlay .mft .btn.p'); await p.waitForTimeout(100); await close();
  const z4 = await p.evaluate(id => { const r = __T.S.res.find(x => x.id === id); return { z: r.reqResolution, n: (r.health || []).length, open: __T.reqFlagOpen(r) }; }, id3);
  ok('A4 Move then save with no seat entry does not resolve as "moved"', !(z4.z && z4.z.choice === 'moved' && z4.n === 0), JSON.stringify(z4));
  // A5 kitchen ticket reachable from the drawer for a flagged booking with no entries
  await p.evaluate(id => __T.openRes(id), id3); await p.waitForTimeout(80);
  const kb = p.locator('#al-move button', { hasText: 'Kitchen ticket' });
  let kt = ''; if (await kb.count()) { await kb.click(); await p.waitForTimeout(60); kt = await p.textContent('#kitchenSlip').catch(() => ''); }
  ok('A5 drawer offers a kitchen ticket with the UNSTRUCTURED section for a flagged booking', /UNSTRUCTURED/.test(kt) && /Coeliac/.test(kt), kt.slice(0, 160) || 'no button');
  ok('A5 kitchen ticket has no guest name', !!kt && !kt.includes(await p.evaluate(id => __T.S.res.find(x => x.id === id).name, id3)));
  await close();
  // A6 walk-in with allergy in notes: seated with no prompt?
  const wk = await p.evaluate(() => { const before = __T.S.res.length; return before; });
  console.log('INFO walk-ins carry staff notes, not a request; the flag only covers request text (code review)');
  ok('0 no JS errors', !errs.length, errs[0]); await b.close(); console.log('FAILS: ' + res.filter(x => !x).length + ' / ' + res.length);
})();
