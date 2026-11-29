'use strict';

// ESC/POS builder for Epson thermal printers (TM-T20/T88/T82/m30 and compatible).
// Text is ASCII-only: non-Latin characters become '?' until an Arabic code page is configured.

const ESC = 0x1b;
const GS = 0x1d;
const LF = 0x0a;
const CHARS_PER_LINE = { 58: 32, 80: 48 }; // Font A at standard paper widths

function ascii(value) {
  return String(value == null ? '' : value)
    .replace(/[–—]/g, '-')
    .replace(/[‘’]/g, "'")
    .replace(/[“”]/g, '"')
    .normalize('NFKD')
    .replace(/[̀-ͯ]/g, '')
    .replace(/[^\x20-\x7e]/g, '?');
}

function wrapText(value, width) {
  const words = ascii(value).split(/\s+/).filter(Boolean);
  const lines = [];
  let current = '';
  for (const word of words) {
    const chunk = word.length > width ? word.slice(0, width) : word;
    if ((current + ' ' + chunk).trim().length > width) {
      if (current) lines.push(current);
      current = chunk;
    } else {
      current = (current + ' ' + chunk).trim();
    }
  }
  if (current) lines.push(current);
  return lines;
}

class Receipt {
  constructor(paperMm) {
    this.width = CHARS_PER_LINE[paperMm];
    if (!this.width) throw new Error('paper width must be 58 or 80 mm');
    this.parts = [Buffer.from([ESC, 0x40])]; // initialise printer
  }
  raw(bytes) { this.parts.push(Buffer.from(bytes)); return this; }
  text(value) { this.parts.push(Buffer.from(ascii(value), 'latin1')); return this; }
  line(value = '') { return this.text(value).raw([LF]); }
  align(mode) { return this.raw([ESC, 0x61, mode]); } // 0 left, 1 centre, 2 right
  bold(on) { return this.raw([ESC, 0x45, on ? 1 : 0]); }
  big(on) { return this.raw([GS, 0x21, on ? 0x11 : 0x00]); }
  rule(ch = '-') { return this.line(ch.repeat(this.width)); }
  pair(left, right) {
    const r = ascii(right).slice(0, Math.max(1, this.width - 2));
    const l = ascii(left).slice(0, Math.max(1, this.width - r.length - 1));
    return this.line(l + ' '.repeat(Math.max(1, this.width - l.length - r.length)) + r);
  }
  feed(lines = 3) { return this.raw([ESC, 0x64, lines]); }
  cut() { return this.feed(3).raw([GS, 0x56, 0x42, 0x00]); } // feed then partial cut
  kick() { return this.raw([ESC, 0x70, 0x00, 0x19, 0xfa]); } // cash drawer, pin 2
  toBuffer() { return Buffer.concat(this.parts); }
}

function money(value) {
  return value == null || value === '' ? 'NOT ENTERED' : Number(value).toFixed(2);
}

function buildCheck(check, paperMm, options = {}) {
  const r = new Receipt(paperMm);
  r.align(1).big(true).bold(true).line(check.restaurant || 'Restaurant');
  r.big(false).bold(false);
  if (check.subtitle) r.line(check.subtitle);
  r.line(`${check.date || ''}  ${check.time || ''}`.trim());
  r.align(0).rule();
  r.pair('Guest', check.guest || '-');
  r.pair('Party', String(check.party || '-'));
  r.pair('Table', check.table || '-');
  r.pair('Server', check.server || '-');
  r.rule();
  for (const item of check.items || []) {
    r.pair(`${item.qty || 1} x ${item.name}`, money(item.amount));
  }
  if ((check.items || []).length) r.rule();
  if (check.deposit) r.align(2).pair('Deposit paid', money(check.deposit));
  r.align(2).bold(true).pair('TOTAL (SAR)', money(check.total)).bold(false).align(0);
  if (check.managerComment) {
    r.rule();
    r.line('Manager note:');
    wrapText(check.managerComment, r.width).forEach((l) => r.line(l));
  }
  r.rule();
  r.align(1).line(check.footer || 'Thank you for dining with us');
  if (options.kick) r.kick();
  r.cut();
  return r.toBuffer();
}

function buildTest(printerName, paperMm) {
  const r = new Receipt(paperMm);
  r.align(1).bold(true).line('TableVue print test').bold(false);
  r.line(printerName || 'printer');
  r.line(new Date().toISOString().replace('T', ' ').slice(0, 19));
  r.rule();
  r.align(0).line('If this prints, the printer is set up.');
  r.cut();
  return r.toBuffer();
}

// Real-time status: DLE EOT 1 = printer status (bit 3 offline), DLE EOT 4 = paper sensor (bit 2 near end, bit 5 end).
const STATUS_ONLINE = Buffer.from([0x10, 0x04, 0x01]);
const STATUS_PAPER = Buffer.from([0x10, 0x04, 0x04]);

function parseOnline(byte) { return (byte & 0x08) === 0; }
function parsePaper(byte) { return { paperOut: (byte & 0x20) !== 0, paperLow: (byte & 0x04) !== 0 }; }

module.exports = { buildCheck, buildTest, wrapText, ascii, STATUS_ONLINE, STATUS_PAPER, parseOnline, parsePaper, CHARS_PER_LINE };
