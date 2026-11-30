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
  const basics = async p => { await p.fill('input[aria-label="Your name"]', 'Noor'); await p.fill('input[aria-label="Phone"]', '+966 55 123 4567'); await p.locator('.slot').first().click(); };
  // 1. optional: books without any allergy
  let p = await page(); await basics(p);
  ok('1 general Requests field no longer asks for allergies', !/llerg/i.test(await p.getAttribute('textarea[aria-label="Requests"]', 'placeholder')));
  await p.click('button:has-text("Request this table")'); await p.waitForTimeout(100);
  ok('1 allergy is optional: booking completes with none', p.posts.length === 1 && p.posts[0].health.entries.length === 0 && p.posts[0].health.remember === null && /Thank you/.test(await p.textContent('#app')), JSON.stringify(p.posts[0] && p.posts[0].health));
  await p.close();
  // Tariq F-1: keywords in Requests → hint + flag, text never dropped
  p = await page(); await basics(p); await p.fill('textarea[aria-label="Requests"]', 'My son has a peanut allergy'); await p.waitForTimeout(30);
  ok('7 Tariq F-1: allergy words in Requests → "This looks like an allergy, please add it in the allergy section."', (await p.textContent('#req-hint')) === 'This looks like an allergy, please add it in the allergy section.');
  await p.click('button:has-text("Request this table")'); await p.waitForTimeout(100);
  ok('7 Tariq F-1: request flagged in the payload and the text is kept', p.posts.length === 1 && p.posts[0].request_flagged === true && p.posts[0].request === 'My son has a peanut allergy');
  await p.close();
  p = await page(); await basics(p); await p.fill('textarea[aria-label="Requests"]', 'Window seat, anniversary'); await p.click('button:has-text("Request this table")'); await p.waitForTimeout(100);
  ok('7 ordinary request: no hint, not flagged', p.posts.length === 1 && p.posts[0].request_flagged === false);
  await p.close();
  await p.close();
  // 2. per seat, relay notice, remember
  p = await page(); await basics(p);
  await p.click('button[aria-label="More guests"]'); await p.click('button[aria-label="More guests"]');   // party 4
  ok('2 remember box hidden until the booker adds their own entry; relay notice hidden', await p.isHidden('#h-remember') && await p.isHidden('#h-agree'));
  await p.click('#h-add'); await p.fill('#health .hrow[data-seat="S1"] textarea', 'Sesame allergy');
  ok('2 S1 entry → "Remember" shown and UNTICKED by default', await p.isVisible('#h-remember') && !(await p.isChecked('#h-remember')));
  ok('2 S1 cannot be marked a child', await p.isHidden('#health .hrow[data-seat="S1"] input[aria-label="Child"]'));
  await p.click('#h-add'); await p.fill('#health .hrow[data-seat="S2"] textarea', 'Coeliac');
  ok('2 entry for another seat shows "You confirm these guests agreed to share this with the restaurant"', await p.isVisible('#h-agree') && /You confirm these guests agreed to share this with the restaurant/.test(await p.textContent('#health')));
  const opts = await p.locator('#health .hrow[data-seat="S2"] select[aria-label="Seat"] option').allTextContents();
  ok('2 seats are labels only (S2, S3…), never names', opts.every(o => /^S\d+( \(you\))?$/.test(o)) && !opts.includes('S1 (you)'), opts.join(','));
  await p.click('button:has-text("Request this table")'); await p.waitForTimeout(50);
  ok('2 relayed entry without the agreement tick is blocked', p.posts.length === 0 && /confirm your guests agreed/.test(await p.textContent('.err-t')));
  // child
  await p.click('#h-add'); await p.locator('#health .hrow[data-seat="S3"] input[aria-label="Child"]').check(); await p.fill('#health .hrow[data-seat="S3"] textarea', 'Milk');
  const g = await p.locator('#health .hrow[data-seat="S3"] select[aria-label="Guardian"] option').allTextContents();
  ok('3 child seat requires a guardian: booker or adult seat only (not another child)', await p.isVisible('#health .hrow[data-seat="S3"] select[aria-label="Guardian"]') && g.includes('Guardian: S1 (you)') && g.includes('Guardian: S2'), g.join(','));
  await p.selectOption('#health .hrow[data-seat="S3"] select[aria-label="Guardian"]', '');
  await p.check('#h-agree'); await p.click('button:has-text("Request this table")'); await p.waitForTimeout(50);
  ok('3 child without a guardian is blocked', p.posts.length === 0 && /guardian/.test(await p.textContent('.err-t')));
  await p.selectOption('#health .hrow[data-seat="S3"] select[aria-label="Guardian"]', '2');
  ok('4 notes capped at 140 chars (server limit)', await p.getAttribute('#health textarea', 'maxlength') === '140');
  await p.click('button:has-text("Request this table")'); await p.waitForTimeout(100);
  const pl = p.posts[0] && p.posts[0].health;
  ok('4 payload: per-seat entries with server labels, relayed flag, guardian', !!pl && pl.entries.length === 3 &&
    pl.entries[0].seat_label === 'S1' && pl.entries[0].is_minor === false && !pl.entries[0].relayed && pl.entries[1].seat_label === 'S2' && pl.entries[1].relayed &&
    pl.entries[2].seat_label === 'S3' && pl.entries[2].is_minor === true && pl.entries[2].guardian_seat === 'S2', JSON.stringify(pl));
  ok('4 each consent records wording version (placeholder) + language + source', !!pl && pl.entries.every(e => /PENDING_COUNSEL/.test(e.consent.wording_version) && e.consent.lang === 'en' && e.consent.at) &&
    pl.entries[0].consent.source === 'self' && pl.entries[1].consent.source === 'booker_relay' && pl.entries[2].consent.source === 'guardian');
  ok('5 remember not sent when left unticked', !!pl && pl.remember === null);
  ok('0 no JS errors', !p.errs.length, p.errs[0]); await p.close();
  // remember ticked → only S1, own consent purpose
  p = await page(); await basics(p); await p.click('#h-add'); await p.fill('#health .hrow[data-seat="S1"] textarea', 'Peanut'); await p.check('#h-remember');
  await p.click('button:has-text("Request this table")'); await p.waitForTimeout(100);
  const r2 = p.posts[0].health.remember;
  ok('5 ticked remember → separate profile consent for S1 only, versioned', !!r2 && r2.purpose === 'health_data_allergy_profile' && r2.seat === 'S1' && /PENDING_COUNSEL/.test(r2.wording_version) && r2.lang === 'en' && r2.source === 'web');
  ok('5 remember is separate from accepting the booking (booking sends without it)', p.posts.length === 1);
  await p.close();
  // party shrink drops rows beyond the party; 320px no overflow
  p = await page({ width: 320, height: 800 }); await basics(p); await p.click('button[aria-label="More guests"]'); await p.click('#h-add'); await p.click('#h-add'); await p.click('#h-add');
  await p.locator('#health .hrow[data-seat="S2"] input[aria-label="Child"]').check();
  const ov = await p.evaluate(() => document.documentElement.scrollWidth - innerWidth);
  await p.click('button[aria-label="Fewer guests"]');
  ok('6 fewer guests removes entries for seats that no longer exist', await p.locator('#health .hrow').count() === 2 && await p.locator('#health .hrow[data-seat="S3"]').count() === 0);
  ok('6 320px: no horizontal overflow', ov <= 1, String(ov));
  const small = await p.evaluate(() => [...document.querySelectorAll('#health button,#health select,#health input')].filter(e => e.offsetParent).map(e => e.getBoundingClientRect()).filter(r => r.height < 22).length);
  ok('6 touch targets in the allergy panel are not tiny', small === 0, String(small));
  await p.close(); await b.close(); console.log('FAILS: ' + res.filter(x => !x).length + ' / ' + res.length);
})();
