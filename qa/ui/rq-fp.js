const { chromium } = require('playwright'); const fs = require('fs'); const path = require('path');
const FILE = path.resolve(process.argv[2]);
(async () => {
  const src = fs.readFileSync(FILE, 'utf8'); const k = src.lastIndexOf('})();\n</script>');
  const html = src.slice(0, k) + 'window.__T={S:S,healthInText:healthInText,resForm:resForm,openRes:openRes};\n' + src.slice(k);
  const b = await chromium.launch(); const res = []; const ok = (n, c, d) => { res.push(c); console.log((c ? 'PASS ' : 'FAIL ') + n + (d && !c ? ' — ' + String(d).slice(0, 200) : '')); };
  const p = await (await b.newContext({ viewport: { width: 1180, height: 820 } })).newPage(); const errs = [];
  p.on('pageerror', e => errs.push(e.message)); p.on('dialog', d => d.dismiss());
  await p.clock.install({ time: new Date('2026-11-28T17:00:00Z') });
  await p.route(/fonts\./, r => r.abort()); await p.route('file://' + FILE, r => r.fulfill({ contentType: 'text/html', body: html }));
  await p.goto('file://' + FILE); await p.waitForTimeout(300);
  const fp = await p.evaluate(() => { const c = ['Hi Hazel, your table is ready', 'Dear Joseph (جوزيف), see you at 8', 'Welcome back Almondo', 'Table for Mr Fischer at 8', 'Mrs Begg, confirmed', 'Hi Nutan, see you soon', 'مرحبا جوزيف، طاولتك جاهزة', 'Hi Dina, the Peanuts-themed party room is booked', 'Your milkshake bar booking', 'Hi Egbert', 'Hello Soyeon', 'Hi Lebanon fans', 'Mr Fish, table 4']; const o = {}; c.forEach(x => o[x] = __T.healthInText(x, 'Nobody')); return o; });
  for (const [k, v] of Object.entries(fp)) console.log('INFO ' + (v ? 'BLOCKED ' : 'sends   ') + k);
  // F-2 notice
  await p.evaluate(() => __T.resForm({ party: 2 })); await p.waitForTimeout(60);
  await p.fill('#overlay .fg input.in >> nth=0', 'Free Text Guest');
  await p.fill('#overlay textarea[placeholder^="What the guest"]', 'Severe shellfish allergy');
  const hint = await p.textContent('#overlay'); ok('F1 hint asks the host to enter the allergy by seat', /by seat|per seat|for (a|each) seat/i.test(hint), hint.slice(0, 200));
  await p.click('#overlay .mft .btn.p'); await p.waitForTimeout(80);
  const id = await p.evaluate(() => (__T.S.res.filter(x => x.name === 'Free Text Guest').pop() || {}).id);
  await p.evaluate(() => { const o = document.getElementById('overlay'); o.classList.remove('on'); o.replaceChildren(); });
  await p.evaluate(id => __T.openRes(id), id); await p.waitForTimeout(80);
  const dr = await p.textContent('#drawer'); ok('F2 drawer warns the kitchen ticket is empty for a free-text allergy', /kitchen/i.test(dr) && /(empty|no seat|not on|enter .*seat)/i.test(dr), dr.slice(0, 300));
  ok('0 no JS errors', !errs.length, errs[0]); await b.close(); console.log('FAILS: ' + res.filter(x => !x).length + ' / ' + res.length);
})();
