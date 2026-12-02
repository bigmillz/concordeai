// The page's side of the live words (NOTES 6b772): how long a partial takes from the
// shell's bridge into the composer. Headless Chromium (Playwright's, mock keychain,
// closed at the end; Blink, not the app's WKWebView) on a dev copy's real page, the
// C++ shell's bridge stubbed (window.pywebview.api.voice), Cmd+D dispatched, then a
// recorded run's partials replayed through window.__concordeVoice at their own times.
// Per partial: the handler's own time (sync), whether the composer holds the text when
// it returns (no debounce, no throttle), the next frame's time, and layout counts.
// usage: node page_flow.js PORT KEY TOKEN RUN.json CLIPID [--fast]
const path = require('path');
const {chromium} = require(process.env.PW || 'playwright');
const fs = require('fs');
const [port, key, tok, runPath, clip] = process.argv.slice(2);
const run = JSON.parse(fs.readFileSync(runPath, 'utf8'));
const c = run.clips.find(x => x.id === clip);
const parts = c.events.filter(r => r.ev.ev === 'partial').map(r => [r.t, r.ev.text]);
(async () => {
  const b = await chromium.launch({args: ['--use-mock-keychain']});
  try {
    const ctx = await b.newContext({viewport: {width: 1100, height: 720}});
    await ctx.addCookies([{name: 'millen_key_' + port, value: key, domain: '127.0.0.1', path: '/'}]);
    await ctx.addInitScript((tok) => {
      window.__calls = [];
      window.pywebview = {api: {api_token: async () => tok,
        voice: async (cmd) => { window.__calls.push(cmd);
          if (cmd.act === 'start') return {ok: true, u: 1, engine: 'analyzer', locale: 'en-US'};
          if (cmd.act === 'warm') return {ok: true, engine: 'analyzer', locale: 'en-US', ready: true};
          return {ok: true}; }}};
    }, tok);
    const page = await ctx.newPage();
    const errs = [];
    page.on('pageerror', e => errs.push(String(e).slice(0, 200)));
    await page.goto('http://127.0.0.1:' + port + '/', {waitUntil: 'load'});
    await page.waitForTimeout(2500);
    await page.evaluate(() => { document.querySelectorAll('[id$="-veil"]').forEach(v => v.hidden = true);
      const p = document.getElementById('palette'); if (p) p.hidden = true;
      document.getElementById('input').focus(); });
    await page.evaluate(() => document.dispatchEvent(new KeyboardEvent('keydown', {key: 'd', code: 'KeyD', metaKey: true, bubbles: true, cancelable: true})));
    await page.waitForTimeout(300);
    const res = await page.evaluate(async (parts) => {
      const input = document.getElementById('input');
      const out = [];
      const t0 = performance.now();
      for (const [t, text] of parts) {
        const due = t0 + t;
        while (performance.now() < due) await new Promise(r => setTimeout(r, Math.max(0, due - performance.now())));
        const a = performance.now();
        window.__concordeVoice({ev: 'partial', u: 1, text});
        const bT = performance.now();
        const shown = input.value.trim() === text.trim();
        const fr = await new Promise(r => setTimeout(() => r(performance.now()), 0));
        out.push({sync: bT - a, shown, next: fr - a, h: input.offsetHeight});
      }
      return out;
    }, parts);
    const sync = res.map(r => r.sync).sort((x, y) => x - y);
    const q = p => sync[Math.min(sync.length - 1, Math.round(p * (sync.length - 1)))];
    console.log(JSON.stringify({clip, partials: res.length, all_shown_at_once: res.every(r => r.shown),
      sync_med_ms: +q(.5).toFixed(2), sync_p95_ms: +q(.95).toFixed(2), sync_max_ms: +sync[sync.length - 1].toFixed(2),
      calls: await page.evaluate(() => window.__calls.map(c => c.act)), errors: errs}));
  } finally { await b.close(); }
})();
