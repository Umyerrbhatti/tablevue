// UX-08c: placing a table opens its config dialog; every dismissal path (Esc, backdrop, ×, Cancel) must remove the
// just-placed table; Save keeps it. Also: Edit details on an existing table + Esc must NOT remove it.
const { chromium } = require('playwright'); const fs = require('fs'); const path = require('path');
const FILE = path.resolve(process.argv[2] || 'ipad-final.html');
(async () => {
  let html = fs.readFileSync(FILE, 'utf8'); const k = html.lastIndexOf('})();\n</script>');
  html = html.slice(0, k) + 'window.__T={S:S,DES:DES,ITEM_TYPES:ITEM_TYPES,placeItem:placeItem,openItemConfig:openItemConfig};\n' + html.slice(k);
  const b = await chromium.launch(); const res = [];
  for (const how of ['Escape', 'backdrop', 'close-x', 'Cancel', 'Save', 'edit-existing+Escape']) {
    const p = await b.newPage({ viewport: { width: 1180, height: 820 } }); const errs = []; p.on('pageerror', e => errs.push(e.message));
    await p.route(/fonts\./, r => r.abort()); await p.route('file://' + FILE, r => r.fulfill({ contentType: 'text/html', body: html }));
    await p.goto('file://' + FILE); await p.waitForTimeout(300);
    await p.locator('#rail .rl', { hasText: 'Floor plan' }).click(); await p.waitForTimeout(200);
    const before = await p.evaluate(() => __T.S.tables.length);
    if (how.startsWith('edit-existing')) await p.evaluate(() => __T.openItemConfig(__T.S.tables[0]));
    else {
      // real click flow: pick the first table tool, then click on the canvas
      await p.locator('button.pk').first().click(); await p.waitForTimeout(150);   // palette: first item type
      const svg = p.locator('svg[style*="touch-action"]'); await svg.scrollIntoViewIfNeeded(); const bb = await svg.boundingBox();
      await p.mouse.click(bb.x + bb.width * 0.93, bb.y + bb.height * 0.9);   // empty corner of the canvas
    }
    await p.waitForSelector('#overlay.on .modal');
    const placed = await p.evaluate(() => __T.S.tables.length);
    if (how.includes('Escape')) await p.keyboard.press('Escape');
    else if (how === 'backdrop') await p.mouse.click(5, 815);
    else if (how === 'close-x') await p.click('#overlay .mhd .x');
    else await p.click('#overlay .mft .btn' + (how === 'Save' ? '.p' : ':not(.p)'));
    await p.waitForTimeout(150);
    const after = await p.evaluate(() => ({ n: __T.S.tables.length, open: document.getElementById('overlay').classList.contains('on') }));
    const want = how === 'Save' || how.startsWith('edit') ? before + (how === 'Save' ? 1 : 0) : before;
    const ok = !after.open && after.n === want && (how.startsWith('edit') || placed === before + 1) && !errs.length;
    res.push(ok); console.log((ok ? 'PASS ' : 'FAIL ') + how.padEnd(22) + `before ${before}, after placing ${placed}, after dismiss ${after.n} (want ${want})` + (errs.length ? ' ERR ' + errs[0] : ''));
    await p.close();
  }
  await b.close(); console.log('FAILS: ' + res.filter(x => !x).length + ' / ' + res.length);
})();
