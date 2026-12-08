// Rami · "colour never the only signal" (lead rule): every floor table carries a glyph + status word,
// an aria-label naming its status, and a legend that keys every status with glyph + word.
const { chromium } = require('playwright'); const fs = require('fs'); const path = require('path');
const FILE = path.resolve(process.argv[2]);
(async () => {
  const src = fs.readFileSync(FILE, 'utf8'); const k = src.lastIndexOf('})();\n</script>');
  const html = src.slice(0, k) + 'window.__T={S:S,render:render,tableAt:tableAt,stKey:typeof stKey!=="undefined"?stKey:null,ST_GLYPH:typeof ST_GLYPH!=="undefined"?ST_GLYPH:null};\n' + src.slice(k);
  const b = await chromium.launch(); const res = []; const ok = (n, c, d) => { res.push(c); console.log((c ? 'PASS ' : 'FAIL ') + n + (d && !c ? ' — ' + String(d).slice(0, 260) : '')); };
  const p = await (await b.newContext({ viewport: { width: 1180, height: 820 } })).newPage(); const errs = [];
  p.on('pageerror', e => errs.push(e.message)); p.on('dialog', d => d.dismiss());
  await p.clock.install({ time: new Date('2026-11-28T17:00:00Z') });
  await p.route(/fonts\./, r => r.abort()); await p.route('file://' + FILE, r => r.fulfill({ contentType: 'text/html', body: html }));
  await p.goto('file://' + FILE); await p.waitForTimeout(300);
  await p.evaluate(() => { __T.S.view = 'floor'; __T.render(true); }); await p.waitForTimeout(120);
  const r = await p.evaluate(() => {
    const G = __T.ST_GLYPH || {}; const glyphs = Object.values(G);
    const WORD = /available|free|reserved|arrived|seated|dirty|needs cleaning|clean|blocked|out of service|occupied/i;
    const groups = [...document.querySelectorAll('svg.fsvg g.tbl')];
    const rows = groups.map(g => { const txt = g.textContent || ''; const al = g.getAttribute('aria-label') || (g.querySelector('[aria-label]') || {}).getAttribute?.('aria-label') || '';
      const st = (__T.S.tables.find(t => t.id === g.dataset.tid) && (() => { try { return __T.tableAt(__T.S.tables.find(t => t.id === g.dataset.tid), __T.S.now).st; } catch (e) { return '?'; } })()) || '?';
      return { id: g.dataset.tid, st, glyph: glyphs.some(x => txt.includes(x)), word: WORD.test(txt) || WORD.test(al), aria: WORD.test(al), al }; });
    const legend = document.querySelector('[aria-label="Table status key"]'); const lt = legend ? legend.textContent : '';
    const legendOk = Object.entries(G).map(([k, gl]) => ({ k, gl, has: lt.includes(gl) }));
    const uniq = new Set(glyphs).size === glyphs.length;
    const states = [...new Set(rows.map(x => x.st))];
    return { n: rows.length, noGlyph: rows.filter(x => !x.glyph).map(x => x.id + ':' + x.st), noWord: rows.filter(x => !x.word).map(x => x.id + ':' + x.st),
             noAria: rows.filter(x => !x.aria).map(x => x.id + ':' + x.al), legendMissing: legendOk.filter(x => !x.has).map(x => x.k), legendRole: legend ? legend.getAttribute('role') : null,
             uniq, nGlyph: glyphs.length, states }; });
  ok('C0 floor renders tables (setup)', r.n > 0, JSON.stringify(r).slice(0, 200));
  ok('C1 every table shows a status glyph', r.noGlyph.length === 0, r.noGlyph.join(','));
  ok('C2 every table shows a status word (text or label)', r.noWord.length === 0, r.noWord.join(','));
  ok('C3 every table has an aria-label naming its status', r.noAria.length === 0, r.noAria.slice(0, 6).join(' | '));
  ok('C4 legend keys every status glyph', r.legendMissing.length === 0, r.legendMissing.join(','));
  ok('C5 one distinct glyph per status', r.uniq && r.nGlyph >= 6, JSON.stringify({ uniq: r.uniq, n: r.nGlyph }));
  console.log('INFO states on the floor now: ' + r.states.join(','));
  // C6 greyscale: with colour removed, statuses still distinguishable by glyph text alone
  const gs = await p.evaluate(() => { const map = {}; [...document.querySelectorAll('svg.fsvg g.tbl')].forEach(g => { const t = (g.textContent.match(/[○◐▲●◍✕]/) || ['none'])[0]; const st = (() => { try { const a = __T.tableAt(__T.S.tables.find(x => x.id === g.dataset.tid), __T.S.now); return __T.stKey ? __T.stKey(a) : a.st; } catch (e) { return '?'; } })(); (map[st] = map[st] || new Set()).add(t); });
    return Object.fromEntries(Object.entries(map).map(([k, v]) => [k, [...v]])); });
  const clash = Object.entries(gs).filter(([k, v]) => v.length !== 1);
  ok('C6 each floor status maps to exactly one glyph (distinguishable in greyscale)', clash.length === 0, JSON.stringify(gs));
  ok('0 no JS errors', !errs.length, errs[0]); await b.close(); console.log('FAILS: ' + res.filter(x => !x).length + ' / ' + res.length);
})();
