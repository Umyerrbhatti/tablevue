const fs = require('fs');
const { chromium } = require('playwright');
const path = require('path');
const DEC = path.join(__dirname, '..', 'qrdec', 'node_modules');
const jsQR = require(path.join(DEC, 'jsqr'));
const { PNG } = require(path.join(DEC, 'pngjs'));
const GUEST = process.env.GUEST || '/root/.claude/projects/-home-user/a35065a5-4206-592f-8ecb-7710a975e43a/tool-results/artifact-c9ce1c1a-1795609508-4422.html';
const PORTAL = 'file://' + path.join(__dirname, process.env.PAGE || 'portal-v4.html');
const res = [], errors = [], notes = [];
const ok = (n, c, x) => res.push((c ? 'PASS ' : 'FAIL ') + n + (x ? ' — ' + x : ''));
const decode = buf => { const png = PNG.sync.read(buf); const r = jsQR(new Uint8ClampedArray(png.data), png.width, png.height); return r && r.data; };

(async () => {
  const browser = await chromium.launch();
  async function page(url, vp, opts) {
    const ctx = await browser.newContext(Object.assign({ viewport: vp || { width: 1366, height: 900 } }, opts || {}));
    const p = await ctx.newPage();
    p.on('pageerror', e => errors.push(url.slice(-30) + ' pageerror: ' + e.message));
    p.on('console', m => { if (m.type() === 'error' && !/fonts|net::/.test(m.text())) errors.push('console: ' + m.text()); });
    p.on('dialog', d => { errors.push('dialog: ' + d.message()); d.dismiss(); });
    await p.route(/fonts\.(googleapis|gstatic)/, r => r.abort());
    if (opts && opts.inject) await p.addInitScript(d => { window.TV_RESERVATION = d; }, opts.inject);
    await p.goto(url);
    return p;
  }

  /* ════════ PORTAL ════════ */
  let p = await page(PORTAL);
  const nav = s => p.click('.nav-item[data-screen=' + s + ']');
  const open = async name => { await nav('reservations'); await p.selectOption('#sc-reservations select[aria-label="Date range"]', 'all'); await p.locator('#sc-reservations tbody tr', { hasText: name }).filter({ hasNotText: 'Completed' }).first().click(); };
  ok('core 1.5.0 + qrcode loaded', await p.evaluate(() => TVCore.VERSION === '1.5.0' && typeof qrcode === 'function'));

  await open('Aisha Rahman');
  ok('booked: no Guest confirmation action (gated)', await p.locator('#slide [data-act=guestconf]').count() === 0 && await p.locator('#slide [data-act=confirm]').count() === 1);
  await p.click('#slide [data-act=confirm]');
  ok('after Confirm: Guest confirmation available', await p.locator('#slide [data-act=guestconf]').count() === 1 && (await p.locator('#slide').textContent()).includes('Guest link issued'));
  await p.keyboard.press('Escape');

  await open('Walid Haddad');
  await p.click('#slide [data-act=guestconf]');
  const link = (await p.locator('#conf-link').textContent()).trim();
  ok('link = linkBase + 26-char token', /^https:\/\/tablevue\.app\/r\/[A-Z2-9]{26}$/.test(link), link);
  const qrTxt = decode(await p.locator('#conf-qr').screenshot());
  ok('portal QR decodes to the exact link', qrTxt === link, String(qrTxt));
  ok('QR holds no guest details', !/Walid|966|Haddad/.test(qrTxt || ''));
  ok('maps link from Settings', (await p.getAttribute('#conf-maps', 'href')) === 'https://www.google.com/maps/search/?api=1&query=Kilo%20Jeddah%2C%20Red%20Sea%20Mall%2C%20Jeddah');
  ok('tel link', (await p.getAttribute('#conf-tel', 'href')) === 'tel:+966126100000');
  const termsT = await p.locator('#conf-terms').textContent();
  ok('terms show accepted version v1', termsT.includes('version 1 (accepted by guest)') && termsT.includes('Moving your booking may change'));
  await p.click('#btn-text-link');
  ok('text-link message contains link', (await p.inputValue('#overlay textarea[aria-label="Message"]')).includes(link));
  await p.fill('#overlay textarea[aria-label="Message"]', 'no link here'); await p.click('#btn-send-link');
  ok('message without link refused inline', (await p.locator('#text-err').textContent()).includes('Keep the booking link'));
  const chans = await p.$$eval('#link-channel option', o => o.map(x => x.value));
  ok('channels are WhatsApp + email only (no SMS)', JSON.stringify(chans) === '["whatsapp","email"]', chans.join(','));
  await p.fill('#overlay textarea[aria-label="Message"]', 'Hi Walid, your link: ' + link); await p.selectOption('#link-channel', 'email');
  await p.fill('#link-email', 'walid@'); await p.click('#btn-send-link');
  ok('bad email refused inline', (await p.locator('#text-err').textContent()).includes('valid email') && await p.locator('#overlay').isVisible());
  await p.fill('#link-email', 'walid.haddad@example.com'); await p.click('#btn-send-link');
  const slideT = await p.locator('#slide').textContent();
  ok('link queued by email + logged on booking', slideT.includes('Guest link queued by email to the guest\'s email on file') && !slideT.includes('walid.haddad@example.com'));
  ok('no SMS anywhere in page scripts', await p.evaluate(() => !/['"]sms['"]|by SMS/i.test([...document.scripts].map(s => s.textContent).join('\n'))));
  await p.keyboard.press('Escape');

  /* terms v2 published later: confirmation must still show v1 for Walid */
  await nav('settings');
  await p.fill('#settings-dyn textarea[aria-label="Deposit terms text"]', 'Version two wording.'); await p.click('#btn-publish-terms');
  await open('Walid Haddad'); await p.click('#slide [data-act=guestconf]');
  ok('after v2 published, Walid still sees v1 text', (await p.locator('#conf-terms').textContent()).includes('version 1') && !(await p.locator('#conf-terms').textContent()).includes('Version two'));
  const link2 = (await p.locator('#conf-link').textContent()).trim();
  ok('token is stable for the booking', link2 === link);
  await p.keyboard.press('Escape');

  /* cancel revokes */
  await p.click('#slide [data-act=cancel]'); await p.click('#btn-confirm-cancel');
  ok('cancel revokes link + hides action', (await p.locator('#slide').textContent()).includes('Guest link revoked') && await p.locator('#slide [data-act=guestconf]').count() === 0);
  ok('revoked booking has no token', await p.evaluate(() => !window.__tv.ALL.filter(r => r.name === 'Walid Haddad' && r.status === 'cancelled')[0].token));
  await p.keyboard.press('Escape');

  /* no phone on booking */
  await p.click('#btn-new'); await p.fill('#overlay input[placeholder="Full name"]', 'No Phone Guest'); await p.click('#btn-create');
  await p.click('#slide [data-act=confirm]'); await p.click('#slide [data-act=guestconf]'); await p.click('#btn-text-link');
  ok('no phone: send disabled + reason', await p.locator('#btn-send-link').isDisabled() && (await p.locator('#text-err').textContent()).includes('No valid phone'));
  await p.keyboard.press('Escape'); await p.keyboard.press('Escape');

  /* Bab: missing address / phone, guest details settings */
  await p.selectOption('.rest-select', 'bab-al-hara');
  await nav('today'); await p.locator('#sc-today .today-row', { hasText: 'Huda Al-Saud' }).locator('[data-act=guestconf]').click();
  const babLoc = await p.locator('#conf-location').textContent();
  ok('missing address warns staff', babLoc.includes('No address yet') && babLoc.includes('No restaurant phone set'));
  ok('Bab QR decodes', !!decode(await p.locator('#conf-qr').screenshot()));
  await p.keyboard.press('Escape');
  await nav('settings');
  await p.fill('#settings-dyn input[data-gkey=phone]', '12'); await p.click('#btn-save-guestdetails');
  ok('guest details: bad phone rejected inline', (await p.locator('#settings-dyn').textContent()).includes('Enter a valid phone number'));
  await p.fill('#settings-dyn input[data-gkey=address]', 'Al-Balad, Jeddah 22234'); await p.fill('#settings-dyn input[data-gkey=phone]', '+966 12 640 0000'); await p.click('#btn-save-guestdetails');
  await nav('today'); await p.locator('#sc-today .today-row', { hasText: 'Huda Al-Saud' }).locator('[data-act=guestconf]').click();
  ok('saved details flow into confirmation', (await p.locator('#conf-location').textContent()).includes('Al-Balad, Jeddah 22234') && (await p.getAttribute('#conf-tel', 'href')) === 'tel:+966126400000');
  await p.keyboard.press('Escape');
  await p.close();

  p = await page(PORTAL, { width: 390, height: 844 });
  await p.click('.nav-item[data-screen=today]');
  await p.locator('#sc-today .today-row', { hasText: 'Maya Chen' }).locator('[data-act=guestconf]').click();
  ok('portal mobile: confirmation modal fits', await p.evaluate(() => { const m = document.querySelector('#overlay .modal').getBoundingClientRect(); return m.width <= innerWidth && document.documentElement.scrollWidth <= innerWidth + 1; }));
  ok('portal mobile: QR decodes', !!decode(await p.locator('#conf-qr').screenshot()));
  await p.screenshot({ path: path.join(__dirname, 'conf-portal-mobile.png') });
  await p.close();

  /* ════════ GUEST PAGE on phones ════════ */
  const GURL = 'file://' + GUEST;
  const realistic = {
    restaurant: { name: 'Kilo Jeddah', address: 'Red Sea Mall, King Abdulaziz Rd, Al Zahra, Jeddah 23522', mapsQuery: 'Kilo Jeddah, Red Sea Mall, Jeddah', phone: '+966 12 610 0000' },
    reservation: { ref: 'TV7K2Q9M', token: 'ABCDEFGHJKLMNPQRSTUVWXYZ23', guestFirst: 'Abdulrahman-Mohammed', date: '2026-11-25', time: '20:30', duration: '120 min', covers: 12, status: 'confirmed' },
    terms: { version: 1, text: 'A deposit secures your table and is deducted from your final bill. Cancel at least 48 hours before your booking for a full refund. Later cancellations and no-shows forfeit the deposit.', accepted: true, acceptedAt: '2026-11-20' },
    deposit: { amount: 250, status: 'collected' }, linkBase: 'https://tablevue.app/r/'
  };
  const widths = [320, 360, 375, 390, 414, 430];
  for (const scheme of ['dark', 'light']) {
    for (const w of widths) {
      const g = await page(GURL, { width: w, height: 800 }, { colorScheme: scheme, inject: realistic, isMobile: true, hasTouch: true, deviceScaleFactor: 2 });
      const m = await g.evaluate(() => {
        const ov = document.documentElement.scrollWidth - innerWidth;
        const btns = [...document.querySelectorAll('a.btn')].map(a => ({ t: a.textContent, href: a.getAttribute('href'), h: a.getBoundingClientRect().height, w: a.getBoundingClientRect().width }));
        const lum = c => { const [r, g2, b] = c.map(v => { v /= 255; return v <= .03928 ? v / 12.92 : Math.pow((v + .055) / 1.055, 2.4); }); return .2126 * r + .7152 * g2 + .0722 * b; };
        const rgb = s => (s.match(/[\d.]+/g) || []).map(Number);
        const bgOf = el => { let e = el; while (e) { const c = rgb(getComputedStyle(e).backgroundColor); if (c.length >= 3 && (c[3] === undefined || c[3] > .5)) return c.slice(0, 3); e = e.parentElement; } return [255, 255, 255]; };
        const cr = el => { const f = rgb(getComputedStyle(el).color).slice(0, 3), b = bgOf(el); const a = lum(f), c = lum(b); return +((Math.max(a, c) + .05) / (Math.min(a, c) + .05)).toFixed(2); };
        const pick = sel => { const e = document.querySelector(sel); return e ? cr(e) : null; };
        return { ov, btns, contrast: { body: pick('h1'), muted: pick('.muted'), label: pick('.lbl'), kicker: pick('.kicker'), mapsBtn: pick('a.btn:not(.out)'), callBtn: pick('a.btn.out'), pill: pick('.pill'), terms: pick('.terms') },
          qr: (() => { const s = document.querySelector('.qr svg').getBoundingClientRect(); return { w: Math.round(s.width) }; })() };
      });
      const tag = `guest ${scheme} ${w}px`;
      ok(tag + ': no horizontal overflow', m.ov <= 1, 'overflow ' + m.ov);
      const maps = m.btns.find(b => /Maps/.test(b.t)), call = m.btns.find(b => /Call/.test(b.t));
      ok(tag + ': maps + call buttons correct', maps && maps.href === 'https://www.google.com/maps/search/?api=1&query=Kilo%20Jeddah%2C%20Red%20Sea%20Mall%2C%20Jeddah' && call && call.href === 'tel:+966126100000');
      ok(tag + ': tap targets >= 44px', m.btns.every(b => b.h >= 44), m.btns.map(b => Math.round(b.h)).join('/'));
      const low = Object.entries(m.contrast).filter(([k, v]) => v !== null && v < 4.5);
      ok(tag + ': text contrast >= 4.5:1 (AA)', low.length === 0, low.map(([k, v]) => k + ' ' + v).join(', '));
      const q = decode(await g.locator('.qr svg').screenshot());
      ok(tag + ': QR decodes to link', q === 'https://tablevue.app/r/ABCDEFGHJKLMNPQRSTUVWXYZ23', 'qr ' + m.qr.w + 'px');
      if (w === 320 || w === 430) await g.screenshot({ path: path.join(__dirname, `guest-${scheme}-${w}.png`), fullPage: true });
      await g.context().close();
    }
  }
  /* maps opens new tab; tel is a tel: link */
  let g = await page(GURL, { width: 390, height: 800 }, { inject: realistic });
  const reqs = []; g.context().on('request', r => reqs.push(r.url()));
  const [pop] = await Promise.all([g.context().waitForEvent('page', { timeout: 5000 }).catch(() => null), g.click('a.btn:not(.out)')]);
  await g.waitForTimeout(800);
  ok('guest: maps opens a new tab requesting Google Maps (sandbox has no internet)', !!pop && reqs.some(u => /^https:\/\/www\.google\.com\/maps\/search\/\?api=1&query=Kilo/.test(u)), reqs.filter(u => /google/.test(u))[0]);
  await g.context().close();

  /* status gating + data edge cases on the guest page */
  const states = { pending: 'not confirmed', arrived: '?', completed: 'Thank you', cancelled: 'cancelled', noshow: 'cancelled', no_show: 'cancelled' };
  for (const [st, expect] of Object.entries(states)) {
    g = await page(GURL, { width: 390, height: 800 }, { inject: Object.assign({}, realistic, { reservation: Object.assign({}, realistic.reservation, { status: st }) }) });
    const txt = (await g.locator('#app').textContent()).replace(/\s+/g, ' ');
    const hasQR = await g.locator('.qr svg').count() > 0;
    notes.push(`status ${st}: QR ${hasQR ? 'SHOWN' : 'hidden'} · "${txt.slice(0, 70)}"`);
    if (st === 'pending' || st === 'cancelled' || st === 'noshow' || st === 'no_show') ok('guest gating: ' + st + ' hides QR', !hasQR);
    if (st === 'arrived') ok('guest: arrived shows checked-in (not "not confirmed")', !hasQR && /checked in/i.test(txt) && !/not confirmed/i.test(txt), txt.slice(0, 60));
    if (st === 'noshow' || st === 'no_show') ok('guest: ' + st + ' shows inactive (not "not confirmed")', !/not confirmed/i.test(txt), txt.slice(0, 60));
    await g.context().close();
  }
  g = await page(GURL + '?demo=1', { width: 390, height: 800 });
  const demoTxt = await g.locator('#app').textContent();
  const demoQR = await g.locator('.qr svg').count() ? decode(await g.locator('.qr svg').screenshot()) : 'none (demo placeholder)';
  notes.push('demo: QR ' + demoQR + '; banner: ' + /Demo – not a real reservation/.test(demoTxt) + '; terms line: ' + (demoTxt.includes('Terms not yet accepted') ? '"Terms not yet accepted" despite acceptedAt' : 'accepted') + '; address: ' + (demoTxt.includes('Add the restaurant address in Settings') ? 'staff placeholder shown to guest' : 'ok'));
  await g.context().close();
  g = await page(GURL, { width: 390, height: 800 }, { inject: Object.assign({}, realistic, { restaurant: Object.assign({}, realistic.restaurant, { address: '', mapsQuery: '', phone: '' }), reservation: Object.assign({}, realistic.reservation, { token: '' }) }) });
  ok('guest: empty token refused (no QR, "not valid")', await g.locator('.qr svg').count() === 0 && /not valid/.test(await g.locator('#app').textContent()));
  await g.context().close();
  g = await page(GURL, { width: 390, height: 800 }, { inject: Object.assign({}, realistic, { reservation: Object.assign({}, realistic.reservation, { guestFirst: '<img src=x onerror=alert(1)>' }) }) });
  ok('guest page escapes injected name', (await g.locator('#app').textContent()).includes('<img src=x') && await g.locator('#app img').count() === 0);
  await g.context().close();
  notes.push('lang attr: ' + await (async () => { const q = await page(GURL, { width: 390, height: 800 }, { inject: realistic }); const l = await q.evaluate(() => document.documentElement.getAttribute('lang')); await q.context().close(); return l === null ? 'missing' : l; })());

  { const src = fs.readFileSync(GUEST, 'utf8'); const app = src.slice(src.lastIndexOf('<script>'));
    ok('guest: app code uses no innerHTML/outerHTML/insertAdjacentHTML/document.write', !/innerHTML|outerHTML|insertAdjacentHTML|document\.write/.test(app)); }
  await browser.close();
  console.log(res.join('\n'));
  console.log('\nNOTES\n' + notes.join('\n'));
  console.log('\nJS errors: ' + errors.length); errors.forEach(e => console.log('  ' + e));
  console.log('FAILS: ' + res.filter(r => r.startsWith('FAIL')).length + ' / ' + res.length);
})();
