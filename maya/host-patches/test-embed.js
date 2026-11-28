// Embed-code escaping: patched iPad host page. Each snippet is parsed back as HTML; it must yield exactly one
// iframe whose title/src round-trip to the original values, with no extra attributes or elements.
const { chromium } = require('playwright'); const fs = require('fs'); const path = require('path');
const FILE = path.resolve(process.argv[2] || 'ipad-patched.html');
const NAMES = ['Kilo Jeddah', 'Al-Hara\'s Kitchen', 'The "Grand" Café', 'Fish &lt;Bar&gt;', 'Tom & Jerry\'s', '<script>alert(1)</script>',
  '" onload="alert(1)', '\' onmouseover=\'alert(1)', 'Bab Al Hara — مطعم باب الحارة', '</iframe><img src=x onerror=alert(1)>', ''];
const SLUGS = ['kilo-jeddah', 'bab al hara', 'a"b', 'x/../y?z=1#h', 'مطعم'];
(async () => {
  let html = fs.readFileSync(FILE, 'utf8'); const k = html.lastIndexOf('})();\n</script>');
  html = html.slice(0, k) + 'window.__T={S:S,embedSnippet:typeof embedSnippet==="function"?embedSnippet:null,widgetCard:widgetCard};\n' + html.slice(k);
  const b = await chromium.launch(); const p = await b.newPage(); const errs = [];
  p.on('pageerror', e => errs.push(e.message)); p.on('dialog', d => { errs.push('DIALOG ' + d.message()); d.dismiss(); });
  await p.route(/fonts\./, r => r.abort()); await p.route('file://' + FILE, r => r.fulfill({ contentType: 'text/html', body: html }));
  await p.goto('file://' + FILE); await p.waitForTimeout(300);
  const res = await p.evaluate(([NAMES, SLUGS]) => {
    const T = window.__T, out = [], base = T.S.restaurant.widgetBase;
    const check = (name, slug) => {
      T.S.restaurant.name = name; T.S.restaurant.slug = slug;
      const card = T.widgetCard(); const snip = [...card.querySelectorAll('textarea')].pop().value;
      const doc = new DOMParser().parseFromString('<body>' + snip + '</body>', 'text/html');
      const els = [...doc.body.querySelectorAll('*')], f = els[0];
      const attrs = f ? [...f.attributes].map(a => a.name).sort().join(',') : '';
      const ok = els.length === 1 && f.tagName === 'IFRAME' && f.getAttribute('title') === 'Book a table at ' + name &&
        f.getAttribute('src') === base + encodeURIComponent(slug.trim()) && attrs === 'height,loading,src,style,title,width' && doc.body.childNodes.length === 1;
      out.push({ ok, name, slug, snip: snip.slice(0, 140) });
    };
    NAMES.forEach(n => check(n, 'kilo-jeddah')); SLUGS.forEach(s => check('Kilo Jeddah', s));
    T.S.restaurant.widgetBase = 'javascript:alert(1)//'; T.S.restaurant.name = 'Kilo'; T.S.restaurant.slug = 'k';
    const s2 = [...T.widgetCard().querySelectorAll('textarea')].pop().value;
    out.push({ ok: /src="https:\/\/tablevue\.app\/widget\/k"/.test(s2), name: 'non-https widgetBase falls back', slug: '', snip: s2.slice(0, 80) });
    return out;
  }, [NAMES, SLUGS]);
  await b.close();
  res.forEach(r => console.log((r.ok ? 'PASS ' : 'FAIL ') + JSON.stringify(r.name) + (r.slug ? ' slug=' + JSON.stringify(r.slug) : '') + (r.ok ? '' : '\n     ' + r.snip)));
  console.log('JS errors/dialogs: ' + errs.length, errs.slice(0, 3)); console.log('FAILS: ' + res.filter(r => !r.ok).length + ' / ' + res.length);
})();
