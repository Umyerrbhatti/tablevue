// iPad host UI audit: 1180x820 landscape. Counts controls under 44x44, checks status-tab clipping, lang/main/h1, late-text contrast.
const { chromium } = require('playwright'); const fs = require('fs'); const path = require('path');
const FILE = path.resolve(process.argv[2]);
(async () => {
  const b = await chromium.launch(); const p = await b.newPage({ viewport: { width: 1180, height: 820 } }); const errs = [];
  p.on('pageerror', e => errs.push(e.message)); await p.route(/fonts\./, r => r.abort());
  await p.goto('file://' + FILE); await p.waitForTimeout(500);
  const r = await p.evaluate(() => {
    const vis = e => { const s = getComputedStyle(e), b = e.getBoundingClientRect(); return s.display !== 'none' && s.visibility !== 'hidden' && b.width > 0 && b.height > 0; };
    const ctl = [...document.querySelectorAll('button,a[href],input:not([type=hidden]),select,textarea,[role=button],[tabindex="0"]')].filter(vis);
    const small = ctl.filter(e => { const b = e.getBoundingClientRect(); return b.width < 44 || b.height < 44; })
      .map(e => (e.getAttribute('aria-label') || e.textContent || e.tagName).trim().slice(0, 18) + ' ' + Math.round(e.getBoundingClientRect().width) + 'x' + Math.round(e.getBoundingClientRect().height));
    const clipped = [...document.querySelectorAll('.tab,.fchip,.qtab')].filter(vis).filter(e => {
      const b = e.getBoundingClientRect(); let p = e.parentElement;
      while (p) { const s = getComputedStyle(p); if (/(auto|scroll|hidden)/.test(s.overflowX)) { const pb = p.getBoundingClientRect(); if (b.right > pb.right + 1 || b.left < pb.left - 1) return true; } p = p.parentElement; }
      return b.right > innerWidth + 1;
    }).map(e => e.textContent.trim());
    const lum = c => { const [r, g, bb] = c.map(v => { v /= 255; return v <= .03928 ? v / 12.92 : Math.pow((v + .055) / 1.055, 2.4); }); return .2126 * r + .7152 * g + .0722 * bb; };
    const rgb = s => (s.match(/[\d.]+/g) || []).map(Number);
    const bgOf = el => { let e = el, acc = null; while (e) { const c = rgb(getComputedStyle(e).backgroundColor); if (c.length >= 3 && (c[3] === undefined || c[3] > .9)) return c.slice(0, 3); e = e.parentElement; } return [10, 10, 10]; };
    const lateEls = [...document.querySelectorAll('*')].filter(e => vis(e) && e.children.length === 0 && /\blate\b/i.test(e.textContent) && e.textContent.length < 40);
    const late = lateEls.map(e => { const f = rgb(getComputedStyle(e).color).slice(0, 3), bg = bgOf(e), a = lum(f), c = lum(bg); return e.textContent.trim().slice(0, 20) + ' ' + ((Math.max(a, c) + .05) / (Math.min(a, c) + .05)).toFixed(2); });
    return { controls: ctl.length, small: small.length, smallList: small.slice(0, 60), clipped, lang: document.documentElement.getAttribute('lang'),
      main: document.querySelectorAll('main,[role=main]').length, h1: document.querySelectorAll('h1').length, late };
  });
  console.log(JSON.stringify(r, null, 1)); console.log('errors', errs); await b.close();
})();
