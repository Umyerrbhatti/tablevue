const { chromium } = require('playwright'); const path = require('path');
const FILE = path.resolve(process.argv[2]), TAG = process.argv[3] || 'x';
(async () => {
  const b = await chromium.launch(); const p = await b.newPage({ viewport: { width: 1180, height: 820 } }); const errs = [];
  p.on('pageerror', e => errs.push(e.message)); p.on('dialog', d => { errs.push('dialog'); d.dismiss(); }); await p.route(/fonts\./, r => r.abort());
  await p.goto('file://' + FILE); await p.waitForTimeout(400);
  const count = () => p.evaluate(() => {
    const vis = e => { const s = getComputedStyle(e), b = e.getBoundingClientRect(); return s.display !== 'none' && s.visibility !== 'hidden' && b.width > 0 && b.height > 0 && b.bottom > 0 && b.top < innerHeight; };
    const scope = document.querySelector('#overlay.on') || document;
    const c = [...scope.querySelectorAll('button,a[href],input:not([type=hidden]),select,textarea')].filter(vis);
    const sm = c.filter(e => { const r = e.getBoundingClientRect(); return r.width < 44 || r.height < 44; }).map(e => (e.getAttribute('aria-label') || e.textContent || e.tagName).trim().slice(0, 16) + ' ' + Math.round(e.getBoundingClientRect().width) + 'x' + Math.round(e.getBoundingClientRect().height));
    return { n: c.length, small: sm.length, ex: sm.slice(0, 6), ov: document.documentElement.scrollWidth - innerWidth };
  });
  const out = {};
  const rails = await p.locator('#rail .rl').count();
  for (let i = 0; i < rails; i++) { const name = (await p.locator('#rail .rl').nth(i).textContent()).trim(); await p.locator('#rail .rl').nth(i).click(); await p.waitForTimeout(250); out['view ' + name] = await count(); if (i === 0) await p.screenshot({ path: TAG + '-1180-floor.png' }); }
  await p.locator('#rail .rl').first().click(); await p.waitForTimeout(200);
  await p.locator('.qi').first().click(); await p.waitForTimeout(250); out['drawer'] = await count(); await p.screenshot({ path: TAG + '-1180-drawer.png' });
  await p.keyboard.press('Escape'); await p.locator('#topbar .btn', { hasText: 'Reservation' }).first().click(); await p.waitForTimeout(250); out['new-res modal'] = await count();
  console.log(JSON.stringify(out)); console.log('errors', errs); await b.close();
})();
