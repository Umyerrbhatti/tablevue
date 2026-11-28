const { chromium } = require('playwright'); const path = require('path');
(async () => {
  const b = await chromium.launch(); let fails = 0, n = 0;
  for (const tag of ['orig', 'patched']) for (const [f, qs] of [['booking', '?demo=1'], ['booking', ''], ['guest', '?demo=1'], ['guest', '']]) {
    const p = await b.newPage({ viewport: { width: 390, height: 800 } }); const errs = []; p.on('pageerror', e => errs.push(e.message));
    await p.goto('file://' + path.resolve(f + '-' + tag + '.html') + qs); await p.waitForTimeout(200);
    const r = await p.evaluate(() => ({ lang: document.documentElement.lang, main: document.querySelectorAll('main,[role=main]').length, h1: [...document.querySelectorAll('h1')].map(h => h.textContent.trim()) }));
    const ok = r.lang === 'en' && r.main === 1 && r.h1.length === 1 && r.h1[0] && !errs.length;
    if (tag === 'patched') { n++; if (!ok) fails++; }
    console.log((ok ? 'PASS ' : 'FAIL ') + tag.padEnd(8) + (f + qs).padEnd(16) + JSON.stringify(r) + (errs.length ? ' ERR ' + errs[0] : ''));
    await p.close();
  }
  await b.close(); console.log('patched FAILS: ' + fails + ' / ' + n);
})();
