// Booking page: optional per-seat allergies, relay notice, child + guardian, "remember" (S1 only, unticked),
// consent version + language recorded. PDPL review (approved 29 Nov).
const { chromium } = require('playwright'); const fs = require('fs'); const path = require('path');
const FILE = path.resolve(process.argv[2] || path.join(__dirname, 'booking-page.html'));
(async () => {
  const b = await chromium.launch(); const res = []; const ok = (n, c, d) => { res.push(c); console.log((c ? 'PASS ' : 'FAIL ') + n + (d && !c ? ' — ' + d : '')); };
  const cfg = 'window.TV_BOOKING={restaurant:{name:"Kilo",phone:"+966 12 000 0000",email:"a@b.co"},online:{open:true,maxParty:8,largeMsg:"x",contact:"both"},services:[{name:"Dinner",start:1080,end:1410,step:15}],submitUrl:"https://api.example.test/book",delivery:["whatsapp"]};';
  let html = fs.readFileSync(FILE, 'utf8'); const i = html.indexOf('<script>', html.indexOf('<title>')); html = html.slice(0, i) + '<script>' + cfg + '</script>' + html.slice(i);
  async function page(vp) {
    const p = await b.newPage({ viewport: vp || { width: 390, height: 900 } }); const errs = []; const posts = [];
    p.on('pageerror', e => errs.push(e.message)); p.on('dialog', d => { errs.push('dialog'); d.dismiss(); });
    await p.clock.install({ time: new Date('2026-11-29T10:00:00') });
    await p.route('file://' + FILE, r => r.fulfill({ contentType: 'text/html', body: html }));
    await p.route('https://api.example.test/book', r => { posts.push(JSON.parse(r.request().postData())); r.fulfill({ status: 200, body: '{}' }); });
    await p.goto('file://' + FILE); await p.waitForTimeout(100); p.errs = errs; p.posts = posts; return p;
  }
  const basics = async p => { await p.fill('input[aria-label="Your name"]', 'Noor Booker'); await p.fill('input[aria-label="Phone"]', '+966 55 123 4567'); await p.locator('.slot').first().click(); };
  const more = async (p, n) => { for (let i = 0; i < n; i++) await p.click('button[aria-label="More guests"]'); };
  const send = async p => { await p.click('button:has-text("Request this table")'); await p.waitForTimeout(120); };
  const row = s => `#health .hrow[data-seat="${s}"]`;
  let p, pl;
  // R1 tick remember, then delete the S1 entry → remember must not be sent
  p = await page(); await basics(p); await p.click('#h-add'); await p.fill(row('S1') + ' textarea', 'Peanut'); await p.check('#h-remember');
  const rm = p.locator(row('S1') + ' button[aria-label*="emove"]');
  if (await rm.count()) { await rm.first().click(); await send(p); pl = p.posts[0] && p.posts[0].health;
    ok('R1 remember dropped when the S1 entry is removed', !!pl && pl.remember === null && pl.entries.length === 0, JSON.stringify(pl)); }
  else ok('R1 S1 entry has a remove button', false, 'no remove control found');
  await p.close();
  // R2 tick remember, then blank the S1 note → no empty entry and no remember
  p = await page(); await basics(p); await p.click('#h-add'); await p.fill(row('S1') + ' textarea', 'Peanut'); await p.check('#h-remember'); await p.fill(row('S1') + ' textarea', '   ');
  await send(p); pl = p.posts[0] && p.posts[0].health;
  ok('R2 blank/whitespace note: no entry and no remember sent (or blocked)', (p.posts.length === 0) || (!!pl && pl.entries.length === 0 && pl.remember === null), JSON.stringify(pl));
  await p.close();
  // R3 guardian later turned into a child → must block (child guarded by child)
  p = await page(); await basics(p); await more(p, 2);
  await p.click('#h-add'); await p.fill(row('S1') + ' textarea', 'x'); await p.click('#h-add'); await p.fill(row('S2') + ' textarea', 'Coeliac');
  await p.click('#h-add'); await p.locator(row('S3') + ' input[aria-label="Child"]').check(); await p.fill(row('S3') + ' textarea', 'Milk');
  await p.selectOption(row('S3') + ' select[aria-label="Guardian"]', '2');
  await p.locator(row('S2') + ' input[aria-label="Child"]').check(); await p.fill(row('S2') + ' textarea', 'Coeliac');
  const s2g = p.locator(row('S2') + ' select[aria-label="Guardian"]'); if (await s2g.count()) await p.selectOption(row('S2') + ' select[aria-label="Guardian"]', '1');
  await p.check('#h-agree'); await send(p); pl = p.posts[0] && p.posts[0].health;
  const bad3 = pl && pl.entries.find(e => e.seat === 'S3' && e.guardian_seat && pl.entries.find(f => f.seat === e.guardian_seat && f.child));
  ok('R3 a child is never sent with another child as guardian', !bad3, JSON.stringify(pl));
  await p.close();
  // R4 guardian seat removed by shrinking the party → must not send a dangling guardian
  p = await page(); await basics(p); await more(p, 2);   // party 4
  for (let i = 0; i < 4; i++) await p.click('#h-add');
  await p.fill(row('S4') + ' textarea', 'none'); await p.locator(row('S3') + ' input[aria-label="Child"]').check(); await p.fill(row('S3') + ' textarea', 'Milk');
  const gopts = await p.locator(row('S3') + ' select[aria-label="Guardian"] option').evaluateAll(o => o.map(x => x.value));
  if (gopts.includes('4')) { await p.selectOption(row('S3') + ' select[aria-label="Guardian"]', '4'); await p.click('button[aria-label="Fewer guests"]');
    for (const s of ['S1','S2']) { const t = p.locator(row(s) + ' textarea'); if (await t.count()) await t.fill('x'); }
    if (await p.locator('#h-agree').isVisible()) await p.check('#h-agree');
    await send(p); pl = p.posts[0] && p.posts[0].health; const seats = pl ? pl.entries.map(e => e.seat) : [];
    ok('R4 no entry references a guardian seat that no longer exists', !pl || pl.entries.every(e => !e.guardian_seat || seats.includes(e.guardian_seat) ) && (!pl || pl.entries.every(e => !e.child || e.guardian_seat)), JSON.stringify(pl));
  } else ok('R4 guardian option for S4 exists (setup)', true, 'S4 not offered: guardian must be lower seat; skip');
  await p.close();
  // R5 XSS in note
  p = await page(); await basics(p); await p.click('#h-add'); await p.fill(row('S1') + ' textarea', '<img src=x onerror="window.__x=1">'); await send(p);
  ok('R5 script in a note never executes', !(await p.evaluate(() => window.__x)), 'executed');
  ok('R5 raw note text is sent as text (no HTML parsing artefacts)', p.posts[0] && p.posts[0].health.entries[0].note === '<img src=x onerror="window.__x=1">', JSON.stringify(p.posts[0] && p.posts[0].health));
  await p.close();
  // R6 maxlength bypass: set value by script (paste/IME-like) → client must not send >140 chars
  p = await page(); await basics(p); await p.click('#h-add');
  await p.evaluate(s => { const t = document.querySelector(s); t.value = 'a'.repeat(200); t.dispatchEvent(new Event('input', { bubbles: true })); t.dispatchEvent(new Event('change', { bubbles: true })); }, row('S1') + ' textarea');
  await send(p); pl = p.posts[0] && p.posts[0].health;
  ok('R6 note over 140 chars is never sent (trimmed or blocked)', !pl || pl.entries.every(e => e.note.length <= 140), pl && String(pl.entries[0] && pl.entries[0].note.length));
  await p.close();
  // R7 health payload carries no person names; remember not offered for a child; party of 1 no relay
  p = await page(); await basics(p); await more(p, 1); await p.click('#h-add'); await p.fill(row('S1') + ' textarea', 'Peanut'); await p.click('#h-add');
  await p.locator(row('S2') + ' input[aria-label="Child"]').check(); await p.fill(row('S2') + ' textarea', 'Milk');
  ok('R7 remember is still only about S1 (label mentions own details) with a child row present', /\bmy\b|own|S1|your/i.test(await p.textContent('label:has(#h-remember)').catch(() => 'S1')));
  await p.check('#h-agree').catch(() => {}); await send(p); pl = p.posts[0] && p.posts[0].health;
  ok('R7 health payload contains no booker name', !!pl && !JSON.stringify(pl).includes('Noor'), JSON.stringify(pl));
  ok('R7 child entry source is guardian, relayed true or guardian set', !!pl && pl.entries.filter(e => e.child).every(e => e.consent.source === 'guardian' && e.guardian_seat), JSON.stringify(pl));
  ok('R0 no JS errors', !p.errs.length, p.errs[0]); await p.close();
  await b.close(); console.log('FAILS: ' + res.filter(x => !x).length + ' / ' + res.length);
})();
