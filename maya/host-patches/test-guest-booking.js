// Tariq #2 (booking requests dropped) and #8 (demo fallbacks) on the guest and booking pages.
const { chromium } = require('playwright'); const path = require('path');
const B = 'file://' + path.resolve(process.argv[2] || 'booking-patched.html'), G = 'file://' + path.resolve(process.argv[3] || 'guest-patched.html');
const cfg = (extra) => Object.assign({ restaurant: { name: 'Kilo Jeddah', logo: '', address: 'Red Sea Mall, Jeddah', phone: '+966 12 610 0000', email: 'book@kilo.example' },
  online: { open: true, maxParty: 8, largeMsg: 'Call us', contact: 'both' }, services: [{ name: 'Dinner', start: 1080, end: 1410, step: 30 }] }, extra || {});
(async () => {
  const b = await chromium.launch(); const res = []; const ok = (n, c, d) => { res.push(c); console.log((c ? 'PASS ' : 'FAIL ') + n + (d && !c ? ' — ' + d : '')); };
  async function open(url, inject, route) {
    const p = await b.newPage({ viewport: { width: 390, height: 800 } }); const errs = []; p.on('pageerror', e => errs.push(e.message)); p.errs = errs;
    if (inject) await p.addInitScript(([k, d]) => { window[k] = d; }, inject);
    if (route) await p.route(route.url, route.handler);
    await p.goto(url); await p.waitForTimeout(150); return p;
  }
  async function fill(p) {
    await p.fill('input[aria-label="Date"]', '2030-01-15'); await p.dispatchEvent('input[aria-label="Date"]', 'change');
    await p.locator('.slot').first().click(); await p.fill('input[aria-label="Your name"]', 'Lina Fares'); await p.fill('input[aria-label="Phone"]', '+966 55 123 4567');
    await p.fill('input[aria-label="Email"]', 'lina@example.com'); await p.fill('textarea[aria-label="Requests"]', 'Peanut allergy');
  }
  // 1) No endpoint configured: never shows "received", keeps the data on screen, offers contact
  let p = await open(B, ['TV_BOOKING', cfg()]); await fill(p); await p.click('button.btn:has-text("Request this table")');
  let t = await p.locator('#app').textContent();
  ok('no endpoint: no "Request received" screen', !/Request received|Thank you/.test(t));
  ok('no endpoint: says not sent + contact buttons', /aren.t available yet/.test(t) && /not been sent/.test(t) && await p.locator('a[href^="tel:"]').count() > 0);
  ok('no endpoint: typed details kept', await p.inputValue('input[aria-label="Your name"]') === 'Lina Fares' && await p.inputValue('textarea[aria-label="Requests"]') === 'Peanut allergy');
  ok('no endpoint: no entry-code promise anywhere', !/entry code/i.test(t), t.match(/.{40}entry code.{20}/i));
  await p.close();
  // 2) Endpoint returns 500: error, stays on form
  let posted = null;
  p = await open(B, ['TV_BOOKING', cfg({ submitUrl: 'https://api.tablevue.test/book' })], { url: 'https://api.tablevue.test/book', handler: r => r.fulfill({ status: 500, body: 'x' }) });
  await fill(p); await p.click('button.btn:has-text("Request this table")'); await p.waitForTimeout(200); t = await p.locator('#app').textContent();
  ok('server error: shows retry error, no thank-you', /couldn.t send your request/.test(t) && !/Request received/.test(t));
  await p.close();
  // 3) Endpoint 201 with delivery route: thank-you only after success, payload complete
  p = await open(B, ['TV_BOOKING', cfg({ submitUrl: 'https://api.tablevue.test/book', delivery: ['whatsapp', 'email'] })], { url: 'https://api.tablevue.test/book', handler: r => { posted = JSON.parse(r.request().postData()); r.fulfill({ status: 201, body: '{}' }); } });
  await fill(p); await p.click('button.btn:has-text("Request this table")'); await p.waitForTimeout(200); t = await p.locator('#app').textContent();
  ok('success: thank-you shown after 2xx', /Request received/.test(t) && /WhatsApp or email/.test(t));
  ok('success: all guest details posted', posted && posted.name === 'Lina Fares' && posted.phone && posted.email === 'lina@example.com' && posted.request === 'Peanut allergy' && posted.party === 2, JSON.stringify(posted));
  await p.close();
  // 4) Success without delivery route: no entry-code promise
  p = await open(B, ['TV_BOOKING', cfg({ submitUrl: 'https://api.tablevue.test/book' })], { url: 'https://api.tablevue.test/book', handler: r => r.fulfill({ status: 201, body: '{}' }) });
  await fill(p); await p.click('button.btn:has-text("Request this table")'); await p.waitForTimeout(200); t = await p.locator('#app').textContent();
  ok('success w/o delivery route: no entry-code promise', /Request received/.test(t) && !/entry code/i.test(t));
  await p.close();
  // 5) Booking demo: banner, submit disabled, nothing sent
  p = await open(B + '?demo=1'); t = await p.locator('#app').textContent();
  ok('booking demo: banner + submit disabled', /Demo – not a real booking page/.test(t) && await p.locator('button.btn', { hasText: 'Demo' }).isDisabled());
  ok('booking pages: 0 JS errors', !p.errs.length, p.errs[0]); await p.close();
  // 6) Guest demo: banner, no QR, token not plausible
  p = await open(G + '?demo=1'); t = await p.locator('#app').textContent();
  ok('guest demo: banner, no scannable QR', /Demo – not a real reservation/.test(t) && await p.locator('.qr svg').count() === 0);
  ok('guest demo: no plausible token in page', !/TV7K2Q9M/.test(await p.content()));
  await p.close();
  await b.close(); console.log('FAILS: ' + res.filter(x => !x).length + ' / ' + res.length);
})();
