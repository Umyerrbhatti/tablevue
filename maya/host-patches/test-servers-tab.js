// UX-01b: Floor screen at 1180x820 — every tab in the floor toolbar must be fully visible: inside the content
// column, left of the queue panel, and not clipped by an overflow container.
const { chromium } = require('playwright'); const path = require('path');
(async () => {
  const b = await chromium.launch(); let fails = 0;
  for (const f of process.argv.slice(2)) for (const [w, hh] of [[1180, 820], [1024, 768], [1366, 1024]]) {
    const p = await b.newPage({ viewport: { width: w, height: hh } }); await p.route(/fonts\./, r => r.abort());
    await p.goto('file://' + path.resolve(f)); await p.waitForTimeout(300);
    await p.locator('#rail .rl', { hasText: /^\W*Floor$/ }).first().click().catch(() => {}); await p.waitForTimeout(200);
    const r = await p.evaluate(() => {
      const q = document.getElementById('queue'), qs = q && getComputedStyle(q).display !== 'none' ? q.getBoundingClientRect().left : innerWidth;
      const c = document.getElementById('content').getBoundingClientRect();
      return [...document.querySelectorAll('#content .toolbar .tab, #content .toolbar button')].filter(e => e.offsetParent).map(e => {
        const bb = e.getBoundingClientRect(); let vis = bb.right;
        for (let a = e.parentElement; a; a = a.parentElement) { const s = getComputedStyle(a); if (/(auto|scroll|hidden)/.test(s.overflowX)) vis = Math.min(vis, a.getBoundingClientRect().right); }
        vis = Math.min(vis, qs, c.right);
        return { t: e.textContent.trim(), right: Math.round(bb.right), visibleTo: Math.round(vis) };
      }).filter(x => x.visibleTo < x.right - 1);
    });
    if (f.includes('final')) fails += r.length;
    console.log(f.padEnd(16), w + 'x' + hh, r.length ? 'CLIPPED ' + JSON.stringify(r) : 'all toolbar controls fully visible');
    await p.close();
  }
  await b.close(); console.log('final FAILS: ' + fails);
})();
