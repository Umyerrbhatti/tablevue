const { chromium } = require('playwright');
const path = require('path');
(async () => {
  const file = 'file://' + path.join(__dirname, process.env.PAGE || '../index.html');
  const browser = await chromium.launch();
  const results = [];
  const errors = [];
  function ok(name, cond, extra) { results.push((cond ? 'PASS ' : 'FAIL ') + name + (extra ? ' — ' + extra : '')); }
  for (const vp of [{ width: 1366, height: 900, n: 'desktop' }, { width: 390, height: 844, n: 'mobile' }]) {
    const page = await browser.newPage({ viewport: { width: vp.width, height: vp.height } });
    page.on('pageerror', e => errors.push(vp.n + ' pageerror: ' + e.message));
    page.on('console', m => { if (m.type() === 'error' && !/fonts\.g|ERR_|net::/.test(m.text())) errors.push(vp.n + ' console: ' + m.text()); });
    page.on('dialog', d => { errors.push('dialog used: ' + d.message()); d.dismiss(); });
    await page.route(/fonts\.(googleapis|gstatic)/, r => r.abort());
    await page.goto(file);
    const T = s => vp.n + ': ' + s;

    // Dashboard flags
    ok(T('dashboard renders flags'), await page.locator('#sc-dashboard .fl').count() > 0);

    // Reservations: two columns + flags
    await page.click('.nav-item[data-screen=reservations]');
    const hdr = await page.locator('#sc-reservations thead th').allTextContents();
    ok(T('reservations has request + notes columns'), hdr.includes('Guest request') && hdr.includes('Staff notes'), hdr.join('|'));
    ok(T('reservations shows A/V/R badges'), await page.locator('#sc-reservations tbody .fl').count() >= 3);

    // Detail slide-over: blue request card, editable notes
    await page.locator('#sc-reservations tbody tr', { hasText: 'Leilani Makoa' }).click();
    ok(T('detail request card read-only'), await page.locator('#slide .req-card').count() === 1 && await page.locator('#slide .req-card textarea, #slide .req-card input').count() === 0);
    await page.locator('#slide textarea').first().fill('Updated staff note <b>x</b>');
    await page.locator('#slide button', { hasText: 'Save notes' }).click();
    ok(T('staff notes saved + escaped'), (await page.locator('#sc-reservations tbody').textContent()).includes('Updated staff note <b>x</b>'));
    // custom tag from picker
    await page.locator('#slide input[aria-label="New tag"]').fill('Celebrity');
    await page.locator('#slide button', { hasText: '+ Add tag' }).click();
    ok(T('custom tag created + applied'), await page.locator('#slide .filter-btn.on', { hasText: 'Celebrity' }).count() === 1);
    ok(T('custom tag in filter dropdown'), (await page.locator('#tagfilter-slot select').textContent()).includes('Celebrity'));
    await page.keyboard.press('Escape');
    ok(T('slide closes on Escape'), !(await page.locator('#slide').evaluate(e => e.classList.contains('on'))));

    // Tag filter across screens
    await page.selectOption('#tagfilter-slot select', 'VIP');
    const vipRows = await page.locator('#sc-reservations tbody tr').count();
    ok(T('tag filter on reservations'), vipRows >= 1 && (await page.locator('#sc-reservations tbody').textContent()).indexOf('Sara Johnson') < 0, vipRows + ' rows');
    await page.click('.nav-item[data-screen=guests]');
    ok(T('tag filter on guests'), (await page.locator('#sc-guests tbody').textContent()).indexOf('Sara Johnson') < 0 && (await page.locator('#sc-guests tbody').textContent()).includes('Mohammed'));
    await page.click('.nav-item[data-screen=floorplan]');
    ok(T('floor has 28 tables'), await page.locator('#sc-floorplan g.fp-svg-tbl').count() === 28);
    ok(T('tag filter dims floor tables'), await page.locator('#sc-floorplan g.fp-svg-tbl[opacity="0.25"]').count() > 0);
    ok(T('floor shows flag dots'), await page.locator('#sc-floorplan svg text').filter({ hasText: '★' }).count() > 0);
    await page.selectOption('#tagfilter-slot select', '');

    // New reservation: validation then allergy auto-tag
    await page.click('#btn-new');
    await page.click('#btn-create');
    ok(T('validation blocks empty name'), (await page.locator('#overlay .ferr').allTextContents()).includes('Guest name is required'));
    await page.fill('#overlay input[placeholder="Full name"]', 'Test Guest');
    await page.fill('#overlay input[type=number]', '25');
    await page.click('#btn-create');
    ok(T('validation blocks party 25'), (await page.locator('#overlay .ferr').allTextContents()).some(t => /between 1 and 20/.test(t)));
    await page.fill('#overlay input[type=number]', '2');
    await page.fill('#overlay input[placeholder="+966 5…"]', '12');
    await page.click('#btn-create');
    ok(T('validation blocks bad phone'), (await page.locator('#overlay .ferr').allTextContents()).some(t => /valid phone/.test(t)));
    await page.fill('#overlay input[placeholder="+966 5…"]', '+966 50 000 1234');
    await page.fill('#overlay textarea >> nth=0', 'Severe shellfish allergy <script>alert(1)</script>');
    await page.fill('#overlay textarea >> nth=1', 'Seat away from kitchen');
    await page.click('#btn-create');
    ok(T('flagged request: "Move to allergy panel" offered before create (Tariq, final)'), await page.isVisible('#fo-move') && await page.isVisible('#fo-save'));
    await page.click('#fo-save');
    ok(T('modal closed after valid submit'), !(await page.locator('#overlay').evaluate(e => e.classList.contains('on'))));
    ok(T('allergy auto-tagged'), await page.locator('#slide .filter-btn.on', { hasText: 'Allergy' }).count() === 1);
    ok(T('flagged request: card shows only the fixed notice, never the text (Tariq, final)'), await page.evaluate(() => { const c = [...document.querySelectorAll('#slide .req-card')].map(e => e.textContent).join(' '); return c.includes('Request flagged: may mention an allergy. Open allergy panel.') && !c.includes('shellfish') && !document.querySelector('#slide script'); }));
    await page.keyboard.press('Escape');

    // Feedback on completed reservation
    await page.click('.nav-item[data-screen=reservations]');
    await page.click('#sc-reservations .filter-btn:has-text("Completed")');
    await page.locator('#sc-reservations tbody tr', { hasText: 'Peter Williams' }).click();
    await page.locator('#slide button', { hasText: 'Update feedback' }).waitFor();
    await page.locator('#slide .star-btn').nth(1).click();
    await page.locator('#slide .card2 textarea').last().fill('Changed my mind, it was too loud.');
    await page.locator('#slide button', { hasText: 'Update feedback' }).click();
    await page.locator('#slide button', { hasText: 'Open guest profile' }).click();
    const prof = await page.locator('#slide').textContent();
    ok(T('guest profile shows comment + rating avg'), prof.includes('Changed my mind') && prof.includes('2.0 ★'), '');
    ok(T('profile has tags editor, notes, history'), prof.includes('Tags') && prof.includes('Guest notes') && prof.includes('Visit history'));
    await page.keyboard.press('Escape');

    // Guests -> profile slide-over
    await page.click('.nav-item[data-screen=guests]');
    await page.locator('#sc-guests tbody tr', { hasText: 'Mohammed Al-Otaibi' }).click();
    ok(T('guest slide-over opens from Guests'), (await page.locator('#slide').textContent()).includes('Guest comments & requests'));
    await page.keyboard.press('Escape');

    // Guest Comments screen
    await page.click('.nav-item[data-screen=comments]');
    const kpi = await page.locator('#sc-comments .stat-row').textContent();
    ok(T('comments KPIs'), /Avg Rating/.test(kpi) && /With Allergy Flag/.test(kpi));
    const before = await page.locator('#sc-comments .cm').count();
    await page.selectOption('#sc-comments select[aria-label="Filter by rating"]', '5');
    const five = await page.locator('#sc-comments .cm').count();
    ok(T('rating filter'), five > 0 && five < before, before + '→' + five);
    await page.selectOption('#sc-comments select[aria-label="Filter by rating"]', '');
    await page.selectOption('#sc-comments select[aria-label="Filter by date"]', 'today');
    ok(T('date filter'), await page.locator('#sc-comments .cm').count() < before);
    await page.selectOption('#sc-comments select[aria-label="Filter by date"]', 'all');
    await page.locator('#sc-comments .cm button', { hasText: 'Flag for follow-up' }).first().click();
    await page.check('#sc-comments input[type=checkbox]');
    const fl = await page.locator('#sc-comments .cm.flagged').count();
    ok(T('follow-up toggle + flagged filter'), fl >= 2 && fl === await page.locator('#sc-comments .cm').count(), fl + ' flagged');
    await page.selectOption('#tagfilter-slot select', 'Allergy');
    ok(T('tag filter on comments'), (await page.locator('#sc-comments .cm').count()) >= 1);
    await page.selectOption('#tagfilter-slot select', '');

    // horizontal overflow check
    const ov = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
    ok(T('no page-level horizontal overflow'), ov <= 1, 'overflow ' + ov);

    // untouched screens still work
    for (const s of ['waitlist', 'reports', 'settings', 'dashboard']) { await page.click('.nav-item[data-screen=' + s + ']'); }
    ok(T('static screens navigable'), await page.locator('#sc-dashboard.active').count() === 1);
    await page.screenshot({ path: path.join(__dirname, 'shot-' + vp.n + '.png') });
    await page.click('.nav-item[data-screen=comments]');
    await page.screenshot({ path: path.join(__dirname, 'shot-comments-' + vp.n + '.png') });
    await page.close();
  }
  await browser.close();
  console.log(results.join('\n'));
  console.log('JS errors: ' + errors.length); errors.forEach(e => console.log('  ' + e));
  console.log('FAILS: ' + results.filter(r => r.startsWith('FAIL')).length);
})();
