const { chromium } = require('playwright'); const fs = require('fs'); const path = require('path');
const FILE = path.resolve(process.argv[2]);
(async () => {
  const src = fs.readFileSync(FILE, 'utf8'); const k = src.lastIndexOf('})();\n</script>');
  const html = src.slice(0, k) + 'window.__T={S:S,resForm:resForm,openRes:openRes,printCheck:printCheck,checkPayload:checkPayload,msgModal:msgModal};\n' + src.slice(k);
  const b = await chromium.launch(); const res = []; const ok = (n, c, d) => { res.push(c); console.log((c ? 'PASS ' : 'FAIL ') + n + (d && !c ? ' — ' + String(d).slice(0, 300) : '')); };
  const p = await (await b.newContext({ viewport: { width: 1180, height: 820 } })).newPage(); const errs = [];
  p.on('pageerror', e => errs.push(e.message)); p.on('dialog', d => d.dismiss());
  await p.clock.install({ time: new Date('2026-11-28T17:00:00Z') });
  await p.route(/fonts\./, r => r.abort()); await p.route('file://' + FILE, r => r.fulfill({ contentType: 'text/html', body: html }));
  await p.goto('file://' + FILE); await p.waitForTimeout(300);
  await p.evaluate(() => __T.resForm({ party: 2 })); await p.waitForTimeout(60);
  await p.fill('#overlay .fg input.in >> nth=0', 'Free Text Guest');
  const req = p.locator('#overlay textarea[placeholder^="What the guest"]'); await req.fill('Severe shellfish allergy');
  const warn = await p.textContent('#overlay');
  ok('F1 host form warns / steers allergy text in Requests to the per-seat panel', /allerg[^]*seat|per.seat|use .*allerg/i.test(warn.replace('Allergies & dietary', '')), 'no warning');
  await p.click('#overlay .mft .btn.p'); await p.waitForTimeout(80);
  const r = await p.evaluate(() => { const r = __T.S.res.filter(x => x.name === 'Free Text Guest').pop(); return r && { id: r.id, tags: r.tags, request: r.request, health: r.health || [] }; });
  ok('F2 booking saved (setup)', !!r, 'not saved'); if (!r) { await b.close(); return; }
  ok('F3 free-text allergy is tagged/flagged for the host (Allergy tag)', r.tags.includes('Allergy'), JSON.stringify(r));
  const ck = await p.evaluate(id => { const r = __T.S.res.find(x => x.id === id); __T.printCheck(r); return JSON.stringify(__T.checkPayload(r)); }, r.id); await p.waitForTimeout(80);
  const slip = await p.textContent('#checkSlip').catch(() => '');
  ok('F4 check slip / receipt payload carries no free-text allergy', !/shellfish|allerg/i.test(slip + ck), slip + ck);
  await p.evaluate(() => { const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); });
  await p.evaluate(id => __T.openRes(id), r.id); await p.waitForTimeout(80);
  const hasKt = await p.locator('#drawer #kt-open').count();
  let kt = ''; if (hasKt) { await p.click('#drawer #kt-open'); await p.waitForTimeout(60); kt = await p.textContent('#kitchenSlip').catch(() => ''); }
  ok('F5 free-text allergy reaches the kitchen ticket (or the host is forced to move it)', /shellfish/i.test(kt), hasKt ? 'kitchen ticket: ' + kt : 'no kitchen ticket offered for this booking');
  await b.close(); console.log('FAILS: ' + res.filter(x => !x).length + ' / ' + res.length);
})();
