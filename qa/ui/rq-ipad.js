const { chromium } = require('playwright'); const fs = require('fs'); const path = require('path');
const FILE = path.resolve(process.argv[2]);
(async () => {
  const src = fs.readFileSync(FILE, 'utf8'); const k = src.lastIndexOf('})();\n</script>');
  const html = src.slice(0, k) + 'window.__T={S:S,healthInText:healthInText,resForm:resForm,openRes:openRes};\n' + src.slice(k);
  const b = await chromium.launch(); const res = []; const ok = (n, c, d) => { res.push(c); console.log((c ? 'PASS ' : 'FAIL ') + n + (d && !c ? ' — ' + d : '')); };
  const p = await (await b.newContext({ viewport: { width: 1180, height: 820 } })).newPage(); const errs = [];
  p.on('pageerror', e => errs.push(e.message)); p.on('dialog', d => { errs.push('dialog:' + d.message()); d.dismiss(); });
  await p.clock.install({ time: new Date('2026-11-28T17:00:00Z') });
  await p.route(/fonts\./, r => r.abort()); await p.route('file://' + FILE, r => r.fulfill({ contentType: 'text/html', body: html }));
  await p.goto('file://' + FILE); await p.waitForTimeout(300);
  const probe = await p.evaluate(() => {
    const cases = {
      'AR allergy (حساسية)': 'نود تذكيركم بحساسية الضيف',
      'AR peanut (فول سوداني)': 'بدون فول سوداني من فضلكم',
      'AR milk (حليب)': 'الطفل لا يشرب الحليب',
      'AR gluten (جلوتين)': 'طبق خالي من الجلوتين',
      'diabetic': 'Your guest is diabetic, we have options',
      'pregnant': 'We noted your wife is pregnant',
      'walnut': 'No walnut in the dessert',
      'almond': 'almond-free cake ready',
      'tree nut (tree nuts)': 'tree nuts removed',
      'Cyrillic e in allergy': 'allеrgy noted',
      'spaced letters': 'a l l e r g y noted',
      'EpiPen': 'please bring the EpiPen',
      'halal (not health)': 'All our food is halal',
      'neutral': 'Hi, your table is confirmed for 8:00 PM.'
    };
    const out = {}; for (const [k, v] of Object.entries(cases)) out[k] = __T.healthInText(v, 'Nobody'); return out; });
  const mustBlock = ['AR allergy (حساسية)', 'AR peanut (فول سوداني)', 'AR milk (حليب)', 'AR gluten (جلوتين)', 'diabetic', 'pregnant', 'walnut', 'almond', 'tree nut (tree nuts)', 'Cyrillic e in allergy', 'spaced letters', 'EpiPen'];
  for (const c of mustBlock) ok('M ' + c + ' blocked', probe[c] === true, 'sent');
  ok('M halal is not over-blocked', probe['halal (not health)'] === false);
  ok('M neutral message sends', probe['neutral'] === false);
  // XSS in a note rendered on drawer + kitchen ticket
  await p.evaluate(() => __T.resForm({ party: 2 })); await p.waitForTimeout(60);
  await p.fill('#overlay .fg input.in >> nth=0', 'Xss Guest');
  await p.click('#h-add').catch(() => {}); await p.waitForTimeout(30);
  await p.fill('#health .hrow[data-seat="S1"] input[aria-label="Allergy or dietary need"]', '<img src=x onerror="window.__x=1">').catch(e => errs.push('fill ' + e.message));
  await p.click('#overlay .mft .btn.p'); await p.waitForTimeout(80);
  const id = await p.evaluate(() => { const r = __T.S.res.filter(x => x.name === 'Xss Guest').pop(); return r && r.id; });
  if (id) { await p.evaluate(id => __T.openRes(id), id); await p.waitForTimeout(80); await p.click('#drawer #kt-open').catch(() => {}); await p.waitForTimeout(80); }
  ok('X note with HTML never executes in drawer or kitchen ticket', !!id && !(await p.evaluate(() => window.__x)), id ? 'executed' : 'booking not saved');
  ok('0 no JS errors', !errs.length, errs[0]);
  await b.close(); console.log('FAILS: ' + res.filter(x => !x).length + ' / ' + res.length);
})();
