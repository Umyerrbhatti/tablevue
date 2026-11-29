const { chromium } = require('playwright');
const path = require('path');
(async () => {
  const file = 'file://' + path.join(__dirname, 'portal-v4.html');
  const browser = await chromium.launch();
  const res = [], errors = [];
  const ok = (n, c, x) => res.push((c ? 'PASS ' : 'FAIL ') + n + (x ? ' — ' + x : ''));
  async function fresh(vp) {
    const page = await browser.newPage({ viewport: vp || { width: 1366, height: 900 } });
    page.on('pageerror', e => errors.push('pageerror: ' + e.message));
    page.on('console', m => { if (m.type() === 'error' && !/fonts|net::/.test(m.text())) errors.push('console: ' + m.text()); });
    page.on('dialog', d => { errors.push('dialog: ' + d.message()); d.dismiss(); });
    await page.route(/fonts\.(googleapis|gstatic)/, r => r.abort());
    await page.goto(file);
    return page;
  }
  const nav = (p, s) => p.click('.nav-item[data-screen=' + s + ']');
  const row = (p, name) => p.locator('#sc-today .today-row', { hasText: name }).first();
  const slideText = p => p.locator('#slide').textContent();
  const toastText = p => p.locator('#toast').textContent();

  let p = await fresh();
  ok('core loaded', await p.evaluate(() => !!window.TVCore && TVCore.VERSION === '1.5.0'));

  /* ── pattern flags ── */
  await nav(p, 'reservations'); await p.selectOption('#sc-reservations select[aria-label="Date range"]', 'all');
  const resTxt = await p.locator('#sc-reservations tbody').textContent();
  ok('Frequent canceller at limit (Omar, 2 cancels)', /Omar Farooq\s*Frequent canceller/.test(resTxt.replace(/\s+/g, ' ')) || (await p.locator('#sc-reservations tbody tr', { hasText: 'Omar Farooq' }).first().textContent()).includes('Frequent canceller'));
  ok('Frequent guest at limit (Sara, 5 visits)', (await p.locator('#sc-reservations tbody tr', { hasText: 'Sara Johnson' }).first().textContent()).includes('Frequent guest'));
  ok('No-show risk at Kilo (Walid, 2 no-shows)', (await p.locator('#sc-reservations tbody tr', { hasText: 'Walid Haddad' }).first().textContent()).includes('No-show risk'));
  ok('no-shows older than 12 months ignored (Rania)', !(await p.locator('#sc-reservations tbody tr', { hasText: 'Rania Saleh' }).first().textContent()).includes('No-show risk'));
  await nav(p, 'guests'); await p.locator('#sc-guests tbody tr', { hasText: 'Walid Haddad' }).click();
  const vp1 = await p.locator('#visit-pattern').textContent();
  ok('profile visit pattern card (Kilo)', vp1.includes('No-show risk') && vp1.includes('Kilo Jeddah'), vp1.replace(/\s+/g, ' ').slice(0, 120));
  await p.keyboard.press('Escape');

  /* ── per restaurant ── */
  await p.selectOption('.rest-select', 'bab-al-hara');
  await nav(p, 'guests'); await p.locator('#sc-guests tbody tr', { hasText: 'Walid Haddad' }).click();
  const vp2 = await p.locator('#visit-pattern').textContent();
  ok('flags are per restaurant (Walid clean at Bab Al-Hara)', !vp2.includes('No-show risk') && vp2.includes('Bab Al-Hara') && /3\s*Visits/.test(vp2), vp2.replace(/\s+/g, ' ').slice(0, 140));
  await p.keyboard.press('Escape');
  await nav(p, 'floorplan');
  ok('floor shows Bab Al-Hara tables only', await p.locator('#sc-floorplan g.fp-svg-tbl').count() === 10);
  await nav(p, 'today');
  const babToday = await p.locator('#sc-today').textContent();
  ok('Today scoped to restaurant', babToday.includes('Huda Al-Saud') && !babToday.includes('Tariq Hussein'));
  await p.click('#btn-new'); await p.waitForSelector('#overlay.on');
  const tblOpts = await p.locator('#overlay select').nth(1).locator('option').allTextContents();
  ok('new booking at Bab uses Bab tables', tblOpts.some(t => t.startsWith('B4')) && !tblOpts.some(t => t.startsWith('T1 ')));
  await p.keyboard.press('Escape');
  await p.selectOption('.rest-select', 'kilo-jeddah');

  /* ── Today: late, running late, arrived, no-show ── */
  await nav(p, 'today');
  ok('Today lists Kilo bookings', (await p.locator('#sc-today').textContent()).includes('Tariq Hussein'));
  ok('Tariq is late (20:00, grace 10, now 20:15)', (await row(p, 'Tariq Hussein').textContent()).includes('Late 15 min'));
  ok('No-show button only when late', await row(p, 'Tariq Hussein').locator('[data-act=no_show]').count() === 1 && await row(p, 'Aisha Rahman').locator('[data-act=no_show]').count() === 0);
  await row(p, 'Aisha Rahman').locator('[data-act=late]').click(); await p.selectOption('#overlay select', '30'); await p.click('#btn-late-save');
  ok('Running late sets ETA', (await row(p, 'Aisha Rahman').textContent()).includes('ETA 8:45 PM'));
  await p.click('#sc-today [data-tab=late]');
  const lateTab = await p.locator('#sc-today').textContent();
  ok('Late tab shows late + running-late', lateTab.includes('Tariq Hussein') && lateTab.includes('Aisha Rahman'));
  await p.click('#sc-today [data-tab=all]');
  await row(p, 'Nadia Boukhalfa').locator('[data-act=arrived]').click();
  ok('Arrived opens count, defaults to whole party', /Mark all \d+ arrived/.test(await p.textContent('#arr-go')));
  await p.click('#arr-go');
  ok('Arrived', (await row(p, 'Nadia Boukhalfa').textContent()).includes('Arrived'));
  await row(p, 'Nadia Boukhalfa').locator('[data-act=seat]').click();
  ok('Seat keeps table', (await row(p, 'Nadia Boukhalfa').textContent()).includes('Seated') && (await row(p, 'Nadia Boukhalfa').textContent()).includes('T1'));
  await row(p, 'Tariq Hussein').locator('[data-act=no_show]').click();
  ok('no-show modal: no deposit message', (await p.locator('#dep-outcome').textContent()).includes('No deposit has been paid'));
  await p.click('#btn-confirm-cancel');
  ok('no-show recorded', (await row(p, 'Tariq Hussein').textContent()).includes('No-show'));

  /* ── refund window boundary ── */
  await nav(p, 'reservations'); await p.selectOption('#sc-reservations select[aria-label="Date range"]', 'all');
  await p.locator('#sc-reservations tbody tr', { hasText: 'Khalid Saeed' }).click();
  await p.click('#slide [data-act=cancel]');
  const at48 = await p.locator('#dep-outcome').textContent();
  ok('cancel EXACTLY 48 h before = refund', at48.includes('48 h before') && at48.includes('will be refunded'), at48);
  await p.click('#btn-confirm-cancel');
  ok('deposit state refunded', (await slideText(p)).includes('Dep. Refunded'));
  await p.keyboard.press('Escape');
  await p.locator('#sc-reservations tbody tr', { hasText: 'Lina Fares' }).click();
  await p.click('#slide [data-act=cancel]');
  const at47 = await p.locator('#dep-outcome').textContent();
  ok('cancel 47 h 45 min before = kept', at47.includes('47 h 45 min') && at47.includes('is kept'), at47);
  await p.click('#btn-confirm-cancel');
  ok('deposit state forfeited', (await slideText(p)).includes('Dep. Forfeited'));
  await p.keyboard.press('Escape');

  /* ── transfer ── */
  await p.locator('#sc-reservations tbody tr', { hasText: 'Brandon Ortiz' }).click();
  await p.click('#slide [data-act=transfer]');
  const tom = await p.evaluate(() => { const d = new Date(); d.setDate(d.getDate() + 1); const z = n => (n < 10 ? '0' : '') + n; return d.getFullYear() + '-' + z(d.getMonth() + 1) + '-' + z(d.getDate()); });
  await p.selectOption('#overlay select[aria-label="New time"]', String(21 * 60 + 30));
  ok('transfer blocked by closed slot', (await p.locator('#tr-msg').textContent()).includes('closed'));
  await p.selectOption('#overlay select[aria-label="New time"]', String(13 * 60));
  const lunchMsg = await p.locator('#tr-msg').textContent();
  ok('transfer to lunch recalculates deposit (per cover 6×150)', lunchMsg.includes('SAR 900') && lunchMsg.includes('T13'), lunchMsg);
  await p.click('#btn-confirm-transfer');
  const sb = await slideText(p);
  ok('transfer keeps chosen table T13', sb.includes('T13') && sb.includes('1:00 PM'));
  ok('unpaid deposit updated to SAR 900, not collected', sb.includes('SAR 900') && sb.includes('Not collected'));
  ok('transfer logged', sb.includes('Transferred from'));
  await p.keyboard.press('Escape');

  await p.locator('#sc-reservations tbody tr', { hasText: 'Yusuf Karimi' }).click();
  await p.click('#slide [data-act=transfer]');
  await p.fill('#overlay input[aria-label="New date"]', tom); await p.dispatchEvent('#overlay input[aria-label="New date"]', 'change');
  await p.selectOption('#overlay select[aria-label="New time"]', String(13 * 60));
  ok('paid deposit rising -> top-up shown', (await p.locator('#tr-msg').textContent()).includes('top-up of SAR 650'));
  await p.click('#btn-confirm-transfer');
  ok('top-up due after transfer', (await slideText(p)).includes('Top-up due'));
  await p.click('#slide [data-act=collect]');
  ok('collect top-up -> collected', (await slideText(p)).includes('Dep. Collected'));
  await p.keyboard.press('Escape');

  await p.locator('#sc-reservations tbody tr', { hasText: 'Aisha Rahman' }).click();
  await p.click('#slide [data-act=transfer]');
  await p.selectOption('#overlay select[aria-label="Table"]', 'T14');
  await p.selectOption('#overlay select[aria-label="New time"]', String(20 * 60));
  ok('transfer refuses occupied table (no silent re-assign)', (await p.locator('#tr-msg').textContent()).includes('T14 is not free'));
  await p.keyboard.press('Escape'); await p.keyboard.press('Escape');

  /* pacing: lower dinner cap, then transfer into a busy slot */
  await nav(p, 'settings');
  await p.fill('#settings-dyn input[aria-label="Dinner covers per 30 min"]', '10'); await p.press('#settings-dyn input[aria-label="Dinner covers per 30 min"]', 'Tab');
  await nav(p, 'reservations'); await p.selectOption('#sc-reservations select[aria-label="Date range"]', 'today');
  await p.locator('#sc-reservations tbody tr', { hasText: 'Maya Chen' }).click();
  await p.click('#slide [data-act=transfer]');
  await p.selectOption('#overlay select[aria-label="New time"]', String(20 * 60 + 15));
  const pace = await p.locator('#tr-msg').textContent();
  ok('transfer respects pacing cap', pace.includes('Slot full'), pace);
  await p.keyboard.press('Escape'); await p.keyboard.press('Escape');
  await nav(p, 'settings');
  await p.fill('#settings-dyn input[aria-label="Dinner covers per 30 min"]', '40'); await p.press('#settings-dyn input[aria-label="Dinner covers per 30 min"]', 'Tab');

  /* ── settings: terms versioning, policy validation, rules ── */
  ok('terms v1 is current', (await p.locator('#settings-dyn').textContent()).includes('Current: v1'));
  await p.fill('#settings-dyn textarea[aria-label="Deposit terms text"]', 'Updated terms: refund if cancelled 48 hours or more before. <script>x</script>');
  await p.click('#btn-publish-terms');
  ok('publishing creates v2', (await p.locator('#settings-dyn').textContent()).includes('Current: v2'));
  await p.click('#btn-publish-terms');
  ok('unchanged text not re-versioned', (await p.locator('#settings-dyn').textContent()).includes('No change from the current version'));
  await p.fill('#settings-dyn input[data-key=amount]', '0'); await p.click('#btn-save-policy');
  ok('policy amount 0 rejected inline', (await p.locator('#settings-dyn').textContent()).includes('Amount must be above 0'));
  await p.fill('#settings-dyn input[data-key=frequentVisits]', '0'); await p.click('#btn-save-rules');
  ok('rule 0 rejected inline', (await p.locator('#settings-dyn').textContent()).includes('Whole number, 1 or more'));
  await p.fill('#settings-dyn input[data-key=frequentVisits]', '6'); await p.click('#btn-save-rules');
  await nav(p, 'reservations'); await p.selectOption('#sc-reservations select[aria-label="Date range"]', 'all');
  ok('threshold change applies (Sara loses Frequent guest at 6)', !(await p.locator('#sc-reservations tbody tr', { hasText: 'Sara Johnson' }).first().textContent()).includes('Frequent guest'));
  await nav(p, 'settings'); await p.fill('#settings-dyn input[data-key=frequentVisits]', '5'); await p.click('#btn-save-rules');

  /* ── new booking with deposit + terms ── */
  await p.click('#btn-new');
  await p.fill('#overlay input[placeholder="Full name"]', 'Deposit Guest');
  await p.fill('#overlay input[type=date]', tom); await p.dispatchEvent('#overlay input[type=date]', 'change');
  await p.selectOption('#overlay select[aria-label="Time"]', String(21 * 60 + 30));
  await p.fill('#overlay input[aria-label="Party size"]', '6');
  ok('closed slot shown on new booking', (await p.locator('#pace-msg').textContent()).includes('closed'));
  await p.click('#btn-create');
  ok('closed slot blocks booking', await p.locator('#overlay.on').count() === 1);
  await p.selectOption('#overlay select[aria-label="Time"]', String(19 * 60 + 30));
  ok('deposit quote shown (dinner per table SAR 250)', (await p.locator('#dep-quote').textContent()).includes('SAR 250'));
  ok('terms v2 shown with text', (await p.locator('#overlay .terms-box').textContent()).includes('v2') && (await p.locator('#overlay .terms-text').textContent()).includes('<script>x</script>'));
  await p.click('#btn-create');
  ok('booking blocked until terms accepted', (await p.locator('#overlay').textContent()).includes('must accept deposit terms v2'));
  await p.check('#overlay input[aria-label="Guest accepted the deposit terms"]');
  await p.click('#btn-create');
  const nb = await slideText(p);
  ok('booking stores accepted version v2', nb.includes('v2 accepted') && nb.includes('SAR 250'));
  await p.keyboard.press('Escape');
  await nav(p, 'reservations'); await p.selectOption('#sc-reservations select[aria-label="Date range"]', 'today');
  await p.locator('#sc-reservations tbody tr', { hasText: 'Walid Haddad' }).filter({ hasText: 'Confirmed' }).first().click();
  ok('older booking keeps v1', (await slideText(p)).includes('v1 accepted'));
  await p.keyboard.press('Escape');

  ok('a11y: <html lang="en">', await p.evaluate(() => document.documentElement.lang === 'en'));
  ok('a11y: exactly one main landmark', await p.evaluate(() => document.querySelectorAll('main,[role=main]').length === 1));
  await nav(p, 'reservations');
  ok('a11y: one h1, names the current screen', await p.evaluate(() => { const h = document.querySelectorAll('h1'); return h.length === 1 && /Reservations/.test(h[0].textContent); }));
  ok('no innerHTML in page source', await p.evaluate(() => !/\.innerHTML\s*=/.test([...document.scripts].map(s => s.textContent).join('\n'))));
  const ov = await p.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
  ok('no horizontal overflow (desktop)', ov <= 1);
  await nav(p, 'today'); await p.screenshot({ path: path.join(__dirname, 'v4-today.png') });
  await nav(p, 'settings'); await p.screenshot({ path: path.join(__dirname, 'v4-settings.png'), fullPage: false });
  await p.close();

  /* mobile pass */
  p = await fresh({ width: 390, height: 844 });
  for (const s of ['today', 'reservations', 'settings', 'guests']) { await nav(p, s); }
  await nav(p, 'today'); await row(p, 'Maya Chen').locator('[data-act=transfer]').click();
  ok('mobile: transfer modal opens', await p.locator('#overlay.on').count() === 1);
  await p.keyboard.press('Escape');
  const ovm = await p.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
  ok('mobile: no horizontal overflow', ovm <= 1, 'overflow ' + ovm);
  await p.screenshot({ path: path.join(__dirname, 'v4-today-mobile.png') });
  await nav(p, 'settings'); await p.screenshot({ path: path.join(__dirname, 'v4-settings-mobile.png') });
  await p.close();

  await browser.close();
  console.log(res.join('\n'));
  console.log('JS errors: ' + errors.length); errors.forEach(e => console.log('  ' + e));
  console.log('FAILS: ' + res.filter(r => r.startsWith('FAIL')).length + ' / ' + res.length);
})();
