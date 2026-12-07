const { chromium } = require('playwright'); const fs = require('fs'); const path = require('path');
const FILE = path.resolve(process.argv[2]);
(async () => {
  const src = fs.readFileSync(FILE, 'utf8'); const k = src.lastIndexOf('})();\n</script>');
  const html = src.slice(0, k) + 'window.__T={S:S,openRes:openRes,render:render,TODAY:TODAY};\n' + src.slice(k);
  const b = await chromium.launch(); const p = await (await b.newContext({ viewport: { width: 1180, height: 820 } })).newPage();
  p.on('dialog', d => d.dismiss()); await p.clock.install({ time: new Date('2026-11-28T17:00:00Z') });
  await p.route(/fonts\./, r => r.abort()); await p.route('file://' + FILE, r => r.fulfill({ contentType: 'text/html', body: html }));
  await p.goto('file://' + FILE); await p.waitForTimeout(300);
  for (const [from, to] of [['booked','Arrived'],['booked','Seated'],['confirmed','Seated'],['confirmed','Completed'],['arrived','Completed']]) {
    const id = await p.evaluate(st => { const r = __T.S.res.find(x => x.date === __T.TODAY && x.status === st && x.tables.length && !x.__u); if (r) r.__u = 1; return r && r.id; }, from);
    if (!id) { console.log(`INFO ${from}→${to}: no fixture`); continue; }
    await p.evaluate(id => __T.openRes(id), id); await p.waitForTimeout(80);
    const calls = await p.evaluate(() => { window.__rpc = []; return 0; });
    await p.locator('#drawer .steps .step', { hasText: new RegExp('^' + to + '$') }).first().click().catch(() => {}); await p.waitForTimeout(100);
    const st = await p.evaluate(id => __T.S.res.find(x => x.id === id).status, id);
    const sheet = await p.evaluate(() => !!document.querySelector('#overlay.on'));
    console.log(`STEP ${from} → ${to}: status now ${st}${sheet ? ' (a sheet/modal opened)' : ''}`);
    await p.evaluate(() => { const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); __T.S.seatFor = null; __T.render(true); });
  }
  await b.close();
})();
