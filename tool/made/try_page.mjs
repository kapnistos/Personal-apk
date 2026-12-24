// Runs one made app in a headless browser, the way Ember's trial run does. Used by build_live.dart.
//   node tool/made/try_page.mjs try page.html            prints {"problems": [...]}
//   node tool/made/try_page.mjs show page.html out.png   uses it a little and saves a picture (add "dark")
import { createRequire } from 'node:module';
import { execSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const require = createRequire(import.meta.url);
let pw;
try { pw = require('playwright'); } catch { pw = require(execSync('npm root -g').toString().trim() + '/playwright'); }
const dir = fileURLToPath(new URL('../../assets/made/', import.meta.url));
const read = (f) => readFileSync(dir + f, 'utf8');
const [mode, file, shot, look] = process.argv.slice(2);
const dark = look === 'dark';
const theme = dark
  ? { dark: true, colors: { bg: '#0f1113', raised: '#1a1d21', fill: '#23272d', ink: '#f2f3f5', muted: '#9aa0a8', line: '#2a2e34', accent: '#5b8cff', 'on-accent': '#ffffff', danger: '#f87171', positive: '#4ade80' } }
  : { dark: false, colors: { bg: '#ffffff', raised: '#f4f5f7', fill: '#e8eaee', ink: '#111214', muted: '#6b7078', line: '#eaecef', accent: '#1a63ff', 'on-accent': '#ffffff', danger: '#dc2626', positive: '#16a34a' } };
const boot = { app: 'App', currency: 'EUR', locale: 'en-GB', userName: 'Sam', theme, data: process.env.MADE_DATA ? JSON.parse(readFileSync(process.env.MADE_DATA, 'utf8')) : {}, lines: 0 };
const head = `<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><style>${read('kit.css')}</style>`;
boot.lines = (head.match(/\n/g) || []).length + (read('runtime.js').match(/\n/g) || []).length;
const json = JSON.stringify(boot).replace(/</g, '\\u003c');
const doc = `${head}<script>${read('runtime.js').replace('/*BOOT*/', () => json)}</script>${readFileSync(file, 'utf8')}`;

const day = (n) => { const d = new Date(Date.now() + n * 864e5); return d.toISOString().slice(0, 10); };
const ember = {
  get_transactions: { income: 1200, spent: 312.4, byCategory: { Groceries: 142.2, 'Eating out': 88.7, Transport: 81.5 }, entries: [1, 2, 3, 5, 8].map((n, i) => ({ date: day(-n), amount: 12.5 + i * 9, kind: 'expense', category: ['Groceries', 'Eating out', 'Transport'][i % 3], note: 'Shop' })) },
  get_money_summary: { income: 1200, spent: 312.4, net: 887.6, byCategory: { Groceries: 142.2, 'Eating out': 88.7, Transport: 81.5 }, budgets: [{ category: 'Groceries', budget: 250, spent: 142.2 }], monthBefore: { income: 1200, spent: 720 } },
  get_recurring: { monthlyOut: 43, monthlyIn: 0, items: [{ name: 'Music', amount: 11, type: 'Streaming', next: day(4), paused: false }] },
  get_calendar: { events: [{ title: 'Lecture', start: `${day(0)}T10:45`, end: `${day(0)}T12:30` }] },
  get_tasks: { tasks: [{ title: 'Hand in report', due: day(1), important: true, done: false }] },
};

const browser = await pw.chromium.launch({ headless: true });
const page = await (await browser.newContext({ viewport: { width: 390, height: 780 }, deviceScaleFactor: 2 })).newPage();
const calls = [];
await page.exposeFunction('__native', async (method, args) => {
  calls.push([method, args]);
  if (method === 'confirm') return { value: true };
  if (method === 'prompt') return { value: args && args.number ? '5' : 'Test' };
  if (method === 'propose') return { value: false };
  if (mode === 'try') return ['read', 'fetch', 'ai'].includes(method) ? { error: 'No connection.' } : { value: null };
  if (method === 'read') return ember[args.what] ? { value: ember[args.what] } : { error: 'Not allowed.' };
  if (method === 'fetch') {
    try {
      const r = await fetch(args.url, { headers: { 'user-agent': 'Ember' } });
      if (!r.ok) return { error: `The site answered with error ${r.status}.` };
      return { value: args.as === 'text' ? await r.text() : await r.json() };
    } catch { return { error: 'No connection.' }; }
  }
  return { value: null };
});
await page.addInitScript(() => {
  if (window === window.top) window.flutter_inappwebview = { callHandler: (_, m, a) => window.__native(m, a) };
});
await page.route('http://host.test/', (r) => r.fulfill({ contentType: 'text/html', body: read('host.html') }));
await page.goto('http://host.test/');
await page.evaluate((d) => window.emberOpen(d), doc);
const until = async (name, ms) => { const end = Date.now() + ms; while (Date.now() < end) { if (calls.some((c) => c[0] === name)) return true; await page.waitForTimeout(50); } return false; };
const problems = [];
if (!await until('ready', 15000)) problems.push('The page did not finish loading. Is there a loop that never ends?');
else {
  if (mode === 'show') { await page.waitForTimeout(2500); await page.screenshot({ path: shot }); }
  await page.evaluate(() => window.emberTell('try'));
  if (!await until('tried', 25000)) problems.push('The page stopped responding while its buttons were pressed.');
  if (mode === 'show') { await page.waitForTimeout(300); await page.screenshot({ path: shot.replace(/\.png$/, '-used.png') }); }
}
problems.unshift(...calls.filter((c) => c[0] === 'problem').map((c) => c[1]));
console.log(JSON.stringify({ problems, calls: mode === 'show' ? calls.filter((c) => !['problem', 'hostReady'].includes(c[0])).map((c) => JSON.stringify(c).slice(0, 160)) : undefined }));
await browser.close();
