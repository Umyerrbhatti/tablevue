// rq-tags.js — G4c tag rule (lead ruling 10 Dec): a custom tag that reads like health text is refused at creation,
// and an existing one is never shown, searched or offered outside the allergy panel. "Allergy" (system tag) is unchanged.
// usage: node rq-tags.js <ipad-host-full.html | portal-v4/tests/portal-v4.html>   (portal auto-detected)
const { chromium } = require('playwright'); const fs = require('fs'); const path = require('path');
const FILE = path.resolve(process.argv[2]);
const HEALTHY = ['Peanut allergy', 'Gluten-free', 'nut free', 'Shellfish', 'حساسية مكسرات', 'Pеanut allergy' /* Cyrillic е */, 'Lactose intolerant'];
const SEED = 'QAX peanut allergy'; // pre-existing bad tag loaded from data
(async () => {
  const src = fs.readFileSync(FILE, 'utf8'); const portal = /function goto\(id\)/.test(src) && /function matchRes\(/.test(src);
  const k = src.lastIndexOf('})();\n</script>');
  const exp = portal ? 'window.__T={S:S,TAGS:TAGS,tagAdder:tagAdder,render:render,goto:goto,matchRes:matchRes,HealthAPI:(typeof HealthAPI!=="undefined"?HealthAPI:null),AR:ALLERGY_RE};\n'
                     : 'window.__T={S:S,TAGS:TAGS,tagAdder:tagAdder,render:render,openRes:openRes,match:match,TODAY:TODAY,HealthAPI:(typeof HealthAPI!=="undefined"?HealthAPI:null),AR:ALLERGY_RE};\n';
  const html = src.slice(0, k) + exp + src.slice(k);
  const b = await chromium.launch(); const p = await (await b.newContext({ viewport: { width: 1280, height: 860 } })).newPage();
  const errs = []; p.on('pageerror', e => errs.push(e.message)); p.on('dialog', d => d.dismiss());
  await p.clock.install({ time: new Date('2026-11-28T17:00:00Z') });
  await p.route(/fonts\./, r => r.abort()); await p.route('file://' + FILE, r => r.fulfill({ contentType: 'text/html', body: html }));
  await p.goto('file://' + FILE); await p.waitForTimeout(300);
  if (!(await p.evaluate(() => !!window.__T))) { console.log('FAIL X0 harness: page did not expose __T — ' + errs.join(' ; ')); console.log('FAILS: 1 / 1'); await b.close(); return; }
  let fails = 0, n = 0; const ok = (id, d, c, info = '') => { n++; if (!c) fails++; console.log(`${c ? 'PASS' : 'FAIL'} ${id} ${d}${info ? ' — ' + info : ''}`); };

  // ---- creation: drive a real tagAdder (input + button) mounted on the page
  await p.evaluate(() => { const box = document.createElement('div'); box.id = 'qa-tag'; document.body.appendChild(box);
    window.__added = []; box.appendChild(__T.tagAdder(t => __added.push(t))); });
  const add = async t => { await p.fill('#qa-tag input', t); await p.click('#qa-tag button'); await p.waitForTimeout(60);
    return p.evaluate(t => ({ added: __added.slice(-1)[0] === t || __added.some(x => x.toLowerCase() === t.toLowerCase()),
      inTags: __T.TAGS.some(x => x.toLowerCase() === t.toLowerCase()), err: (document.querySelector('#qa-tag [role=alert], #qa-tag [aria-live], #qa-tag .ferr') || {}).textContent || '' }), t); };
  for (const [i, t] of HEALTHY.entries()) { const r = await add(t);
    ok('K' + (i + 1), `adder refuses "${t}"`, !r.added && !r.inTags && /health/i.test(r.err), JSON.stringify(r)); }
  await add('Peanut allergy');
  const live = await p.evaluate(() => { const e = [...document.querySelectorAll('#qa-tag *')].find(x => /health/i.test(x.textContent) && !x.children.length);
    return !!(e && e.closest('[role=alert],[aria-live]')); });
  ok('K10', 'refusal message is announced to screen readers (role=alert / aria-live)', live);
  { const h = await add('Halal only');
    ok('K11', '"Halal only" refused; message points to the allergy & dietary panel (lead 10 Dec)', !h.added && !h.inTags && /allerg/i.test(h.err) && /dietary/i.test(h.err), JSON.stringify(h)); }
  for (const t of ['Kosher only', 'حلال فقط']) { const h = await add(t); ok('K11' + (t[0] === 'K' ? 'b' : 'c'), `"${t}" refused (religious diet, tag scope)`, !h.added && !h.inTags, JSON.stringify(h)); }
  if (await p.evaluate(() => !!(__T.HealthAPI && __T.HealthAPI.checkHealthText))) {
    await p.evaluate(() => { window.__hc = __T.HealthAPI.checkHealthText; __T.HealthAPI.checkHealthText = () => Promise.reject(new Error('rate_limited')); });
    const f = await add('Birthday table'); await p.evaluate(() => { __T.HealthAPI.checkHealthText = window.__hc; });
    ok('K12', 'fail-closed: if the server check errors, the tag is not created and staff are told', !f.added && !f.inTags && !!f.err, JSON.stringify(f));
    await p.evaluate(() => { window.__hc2 = __T.HealthAPI.checkHealthText; __T.HealthAPI.checkHealthText = () => Promise.resolve(true); });
    const g = await add('Corner booth'); await p.evaluate(() => { __T.HealthAPI.checkHealthText = window.__hc2; });
    ok('K13', 'server verdict wins: a server "health" answer refuses even a harmless-looking tag', !g.added && !g.inTags, JSON.stringify(g));
  } else ok('K12', 'B3 (lead 10 Dec): tag adder goes through check_health_text (HealthAPI)', false, 'no HealthAPI.checkHealthText on the page');
  { const z = await add('Zabiha only'); ok('K11d', '"Zabiha only" refused (religious diet, tag scope)', !z.added && !z.inTags, JSON.stringify(z)); }
  { const ctx = await p.evaluate(() => (__T.S.healthCalls || []).map(c => c.p_context));
    ok('K14', 'tag adder calls check_health_text with p_context="tag"', ctx.length > 0 && ctx.every(c => c === 'tag'), JSON.stringify(ctx.slice(-3))); }
  { const rq = await p.evaluate(() => ['Halal only please', 'Kosher meal if possible', 'zabiha meat only', 'حلال فقط من فضلك'].map(t => [t, __T.AR.test(t)]));
    ok('K15', 'TG7 client: requests mentioning halal/kosher/zabiha/حلال are NOT health-flagged (tag scope only, lead 06:40)', rq.every(x => !x[1]), JSON.stringify(rq));
    const ctl = await p.evaluate(() => __T.AR.test('Guest has a severe peanut allergy'));
    ok('K16', 'F-2 control: real allergy text in a request is still flagged', ctl); }
  let r = await add('Window seat'); ok('K8', 'control: adder accepts "Window seat"', r.added && r.inTags && !r.err, JSON.stringify(r));
  r = await add('Allergy'); ok('K9', 'system tag "Allergy" still selectable via adder', r.added && !r.err, JSON.stringify(r));

  // ---- existing bad tag: seed on a guest + a today reservation, then look everywhere
  const seeded = await p.evaluate(([SEED, portal]) => { const S = __T.S; const res = S.res || S.reservations || [];
    const day = portal ? null : __T.TODAY; const x = res.find(z => (!day || z.date === day) && z.status !== 'cancelled') || res[0];
    if (!x) return null; x.tags = (x.tags || []).concat([SEED]);
    const g = S.guests && S.guests[x.name.trim().toLowerCase()]; if (g) g.tags = (g.tags || []).concat([SEED]);
    return { id: x.id, name: x.name, guest: !!g }; }, [SEED, portal]);
  ok('E0', 'seeded a reservation with an existing health tag', !!seeded, JSON.stringify(seeded));
  const views = portal ? ['today', 'dashboard', 'reservations', 'floorplan', 'guests', 'waitlist']
                       : ['today', 'dash', 'checkin', 'floor', 'timeline', 'list', 'guests'];
  const leaks = [], shown = [];
  for (const v of views) {
    await p.evaluate(([v, portal]) => { if (portal) __T.goto(v); else { __T.S.view = v; __T.render(true); } }, [v, portal]); await p.waitForTimeout(80);
    const t = await p.evaluate(() => { const c = document.body.cloneNode(true); const q = c.querySelector('#qa-tag'); if (q) q.remove(); return c.outerHTML; });
    if (/QAX/i.test(t)) leaks.push(v); if (/Health tag · see allergy panel/.test(t)) shown.push(v);
  }
  if (!portal && seeded) { await p.evaluate(id => __T.openRes(id), seeded.id); await p.waitForTimeout(80);
    const t = await p.evaluate(() => document.getElementById('drawer') ? document.getElementById('drawer').outerHTML : '');
    if (/QAX/i.test(t)) leaks.push('drawer'); if (/Health tag · see allergy panel/.test(t)) shown.push('drawer'); }
  ok('E1', 'existing health tag text never rendered (DOM incl. attributes, filters)', !leaks.length, 'leaks in: ' + leaks.join(','));
  ok('E2', 'existing health tag replaced by "! Health tag · see allergy panel" somewhere a host sees the row', shown.length > 0, 'shown in: ' + shown.join(','));
  const srch = await p.evaluate(([id, portal]) => { const S = __T.S; const x = (S.res || S.reservations).find(z => z.id === id); const f = portal ? __T.matchRes : __T.match;
    S.tagFilter = ''; S.q = 'qax'; const a = f(x); S.q = 'peanut'; const b2 = f(x); S.q = ''; return { qax: a, peanut: b2 }; }, [seeded && seeded.id, portal]);
  ok('E3', 'search for the health tag text does not match the reservation', !srch.qax && !srch.peanut, JSON.stringify(srch));
  const opts = await p.evaluate(() => [...document.querySelectorAll('select[aria-label="Filter by tag"] option')].map(o => o.textContent));
  ok('E4', 'tag filter never offers a health tag', !opts.some(o => /QAX|peanut|gluten|shellfish|حساسي/i.test(o)), opts.join('|'));
  ok('E5', 'no JS errors', !errs.length, errs.slice(0, 3).join(' ; '));
  console.log(`FAILS: ${fails} / ${n}`); await b.close();
})();
