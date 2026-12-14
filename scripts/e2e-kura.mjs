// scripts/e2e-kura.mjs — ★②実 UI の層★ 管理画面をテスト倉庫 khaw で本物の Playwright で押す（使い捨ての人2人を作り・finally で必ず消し・残り0を数える）
// 手元だけ（倉庫の鍵 ~/.supabase-token が要る＝CI では走らない）。khaw 以外を向く名札なら走らない。
// 使い方: node scripts/e2e-kura.mjs [chromium|webkit ...]
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import crypto from 'node:crypto';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import os from 'node:os';
const require = createRequire(import.meta.url);
const pw = require('playwright');

const REF = 'khawdrnvssdenumbiwfg';             // ★テスト倉庫だけ★
const ROOT = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');
const BROWSERS = process.argv.slice(2).length ? process.argv.slice(2) : ['chromium', 'webkit'];
const OUT = path.join(os.tmpdir(), 'kanri-e2e'); fs.mkdirSync(OUT, { recursive: true });
const cfg = fs.readFileSync(path.join(ROOT, 'js/supa-config.js'), 'utf8');
if (!cfg.includes(REF)) throw new Error('名札が khaw でない＝止める');
const URL_ = `https://${REF}.supabase.co`;
const tok = JSON.parse(fs.readFileSync(process.env.USERPROFILE + '/.supabase-token', 'utf8')).token;
const MG = { Authorization: 'Bearer ' + tok, 'Content-Type': 'application/json', 'User-Agent': 'kanri-e2e' };

async function sql(q) {
  const r = await fetch(`https://api.supabase.com/v1/projects/${REF}/database/query`, { method: 'POST', headers: MG, body: JSON.stringify({ query: q }) });
  const t = await r.text(); if (r.status !== 201 && r.status !== 200) throw new Error('sql ' + r.status + ' ' + t); return JSON.parse(t);
}
const keys = await (await fetch(`https://api.supabase.com/v1/projects/${REF}/api-keys?reveal=true`, { headers: MG })).json();
const svc = (keys.find(k => k.name === 'service_role') || keys.find(k => k.type === 'secret')).api_key;
const AH = { apikey: svc, Authorization: 'Bearer ' + svc, 'Content-Type': 'application/json' };

const stamp = Date.now().toString(36);
const P = crypto.randomBytes(12).toString('base64url') + 'a1';
const made = [];
async function mkUser(tag) {
  const email = `kanri-e2e-${tag}-${stamp}@example.com`;
  const r = await fetch(URL_ + '/auth/v1/admin/users', { method: 'POST', headers: AH, body: JSON.stringify({ email, password: P, email_confirm: true }) });
  const j = await r.json(); if (!j.id) throw new Error('人を作れない ' + JSON.stringify(j));
  made.push(j.id); return { id: j.id, email };
}
const isUuid = s => /^[0-9a-f-]{36}$/.test(s);
async function cleanup() {
  const ids = made.filter(isUuid); if (!ids.length) return;
  const list = ids.map(i => `'${i}'`).join(',');
  await sql(`delete from exally.app_invite_uses where uid in (${list}) or invite_id in (select id from exally.app_invites where created_by in (${list})); delete from exally.app_invites where created_by in (${list}) or used_by in (${list}); delete from exally.app_entitlements where account_id in (${list}); delete from exally.app_admins where account_id in (${list}); delete from exally.app_invite_tries where uid in (${list});`);
  // 招待の準備の試しの行（e2e- の印だけ）と足場の関数を外す
  await sql(`delete from exally.app_invite_apps where checked like 'e2e-%'; drop function if exists public.kanri_e2e_ashiba(uuid);`);
  for (const id of ids) { const r = await fetch(URL_ + '/auth/v1/admin/users/' + id, { method: 'DELETE', headers: AH }); console.log('人を消した', r.status); }
  const left = await sql(`select (select count(*) from auth.users where id in (${list})) u, (select count(*) from exally.app_invites where created_by in (${list})) i, (select count(*) from exally.app_entitlements where account_id in (${list})) e, (select count(*) from exally.app_admins where account_id in (${list})) a, (select count(*) from exally.app_invite_tries where uid in (${list})) t, (select count(*) from exally.app_invite_apps where checked like 'e2e-%') ap, (select count(*) from exally.app_invite_uses where uid in (${list})) us`);
  console.log('残り', JSON.stringify(left[0]));
}

// 小さな配信（作業木をそのまま出す）
const MIME = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css' };
const srv = http.createServer((q, s) => {
  let p = decodeURIComponent(q.url.split('?')[0]); if (p.endsWith('/')) p += 'index.html';
  const f = path.join(ROOT, p); if (!f.startsWith(ROOT) || !fs.existsSync(f)) { s.writeHead(404); return s.end(); }
  s.writeHead(200, { 'Content-Type': MIME[path.extname(f)] || 'application/octet-stream' }); fs.createReadStream(f).pipe(s);
});
await new Promise(r => srv.listen(0, '127.0.0.1', r));
const BASE = `http://127.0.0.1:${srv.address().port}/`;

let ok = 0, ng = 0;
const check = (name, cond, extra = '') => { if (cond) { ok++; console.log('✓', name); } else { ng++; console.log('✗', name, extra); } };

try {
  const adm = await mkUser('adm'), non = await mkUser('non');
  await sql(`insert into exally.app_admins(account_id) values ('${adm.id}'); insert into exally.app_entitlements(account_id, app, plan, email) values ('${adm.id}','mahjong','trial','${adm.email}'), ('${non.id}','daiko','paid','${non.email}'), ('${adm.id}','suite','trial','${adm.email}'), ('${non.id}','payslip','free','${non.email}');`);

  for (const bn of BROWSERS) {
    console.log('── ' + bn);
    // 毎回同じ所から：麻雀は招待の準備なし・管理者の麻雀に「招待の確かめ待ち（足場）」が1行
    await sql(`delete from exally.app_invite_apps where checked like 'e2e-%'; insert into exally.app_invite_tries(app, uid, reason) values ('mahjong','${adm.id}','need_clean_ashiba') on conflict (app, uid) do update set reason = excluded.reason, ashiba_ok_at = null, ashiba_ok_by = null;`);
    const [mjReady] = await sql(`select count(*)::int n from exally.app_invite_apps where app='mahjong'`);
    const b = await pw[bn].launch();
    const ctx = await b.newContext({ viewport: { width: 390, height: 844 }, permissions: bn === 'chromium' ? ['clipboard-read', 'clipboard-write'] : [] });
    const page = await ctx.newPage();
    const errs = []; page.on('pageerror', e => errs.push(String(e))); page.on('console', m => { if (m.type() === 'error' && !/^Failed to load resource/.test(m.text())) errs.push(m.text()); });
    const bads = []; page.on('response', r => { if (r.status() >= 400) bads.push(r.status() + ' ' + r.url().split('?')[0] + (r.url().includes('grant_type=password') ? '?pw' : '')); });
    await page.goto(BASE);
    await page.waitForSelector('#login:not(.hide)');
    check('入口はログイン', await page.isVisible('#email'));

    await page.fill('#email', adm.email); await page.fill('#pw', 'wrong-pass-1'); await page.click('#signin');
    await page.waitForFunction(() => document.getElementById('loginErr').textContent.length > 0);
    check('違うパスワード＝字が出る', (await page.textContent('#loginErr')).includes('入れませんでした'));

    await page.fill('#email', non.email); await page.fill('#pw', P); await page.click('#signin');
    await page.waitForSelector('#denied:not(.hide)', { timeout: 15000 });
    check('管理者でない人＝断る画面', await page.isVisible('#denied') && !(await page.isVisible('#panel')));
    await page.click('#out1'); await page.waitForSelector('#login:not(.hide)');

    await page.fill('#email', adm.email); await page.fill('#pw', P); await page.click('#signin');
    await page.waitForSelector('#panel:not(.hide)', { timeout: 15000 });
    await page.waitForSelector('#list .row', { timeout: 15000 });
    const nAll = await page.locator('#list .row').count();
    const dbAll = (await sql('select count(*)::int n from public.exally_entitlements'))[0].n;
    check('全部の一覧＝倉庫の数', nAll === dbAll, `画面${nAll} 倉庫${dbAll}`);
    check('「全部」では招待の箱を出さない', !(await page.isVisible('#inviteBox')));
    await page.screenshot({ path: path.join(OUT, `kanri-${bn}-zenbu.png`), fullPage: true });

    await page.click('#apps button[data-app="mahjong"]');
    check('麻雀に切り替え＝押された印', (await page.getAttribute('#apps button[data-app="mahjong"]', 'aria-pressed')) === 'true');
    const nMj = await page.locator('#list .row').count();
    const dbMj = (await sql(`select count(*)::int n from public.exally_entitlements where app='mahjong'`))[0].n;
    check('麻雀の一覧＝倉庫の数', nMj === dbMj, `画面${nMj} 倉庫${dbMj}`);
    const trialCnt = await page.textContent('#counts');
    const dbTrial = (await sql(`select count(*)::int n from public.exally_entitlements where app='mahjong' and plan='trial'`))[0].n;
    check('お試しの数＝倉庫', trialCnt.includes('お試し' + dbTrial), trialCnt);

    await page.fill('#q', adm.email.slice(0, 22));
    check('アドレスで探す＝1行', (await page.locator('#list .row').count()) === 1);
    const row = page.locator('#list .row').first();
    await row.locator('button[data-plan="free"]').click();
    await page.waitForFunction(() => document.querySelector('#list .row button[data-plan="free"]')?.getAttribute('aria-pressed') === 'true');
    const p1 = (await sql(`select plan from exally.app_entitlements where account_id='${adm.id}' and app='mahjong'`))[0].plan;
    check('無料に切り替え＝倉庫も free', p1 === 'free', p1);
    check('自分の行に「自分」の印', (await row.locator('.tag').allTextContents()).includes('自分'));
    await row.locator('button[data-plan="disabled"]').click();
    await page.waitForFunction(() => /もう一度押すと変えます/.test(document.getElementById('toast').textContent));
    const t1 = await page.textContent('#toast');
    const p1b = (await sql(`select plan from exally.app_entitlements where account_id='${adm.id}' and app='mahjong'`))[0].plan;
    check('停止は1回目では変えない（倉庫も free のまま）', p1b === 'free' && (await row.locator('button[data-plan="disabled"]').getAttribute('aria-pressed')) === 'false', p1b);
    check('自分の行＝端末が業務を始められなくなると出す', t1.includes('自分の麻雀を停止にすると、その端末で業務を始められなくなります'), t1);
    await row.locator('button[data-plan="disabled"]').click();
    await page.waitForFunction(() => document.querySelector('#list .row button[data-plan="disabled"]')?.getAttribute('aria-pressed') === 'true');
    const p2 = (await sql(`select plan from exally.app_entitlements where account_id='${adm.id}' and app='mahjong'`))[0].plan;
    check('停止に切り替え＝倉庫も disabled', p2 === 'disabled', p2);
    await row.locator('button[data-plan="trial"]').click();
    await row.locator('button[data-plan="trial"]').click();
    await page.waitForFunction(() => document.querySelector('#list .row button[data-plan="trial"]')?.getAttribute('aria-pressed') === 'true');
    await page.fill('#q', '');

    check('麻雀は招待の釦を押せる', await page.isEnabled('#mkInvite'));
    if (mjReady.n === 0) {
      // ★v8★ 準備（app_invite_apps）の無い app は作れない＝字を出す・倉庫に作らない
      await page.click('#mkInvite');
      await page.waitForFunction(() => /招待の準備/.test(document.getElementById('toast').textContent));
      const [nr] = await sql(`select count(*)::int n from exally.app_invites where created_by='${adm.id}'`);
      check('準備の無い麻雀＝作らず「招待の準備が済んでいません」', nr.n === 0 && !(await page.isVisible('#invites [data-url]')), JSON.stringify(nr));
      await sql(`create or replace function public.kanri_e2e_ashiba(p uuid) returns int language sql stable as $f$ select 0 $f$; insert into exally.app_invite_apps(app, ashiba_fn, checked) values ('mahjong', 'public.kanri_e2e_ashiba(uuid)'::regprocedure, 'e2e-${stamp}');`);
    }
    const note = await page.textContent('#inviteNote');
    check('字＝何人でも・ずっと無料・［取り消す］（7日・1回だけは無い）', note.includes('受け取った人は何人でも麻雀をずっと無料で使えます。止めたい時は［取り消す］。') && !/7日|1回だけ|1人だけ/.test(note), note);
    await page.click('#mkInvite');
    await page.waitForSelector('#invites [data-url]');
    const iu = await page.textContent('#invites [data-url]');
    check('招待URL＝麻雀の着く先＋#invite=', /^https:\/\/mahjong-dtm-test\.vercel\.app\/#invite=[A-Za-z0-9_-]{20,}$/.test(iu), iu.replace(/=.*/, '=…'));
    const tokRaw = iu.split('#invite=')[1];
    const inDb = await sql(`select count(*)::int n, count(*) filter (where token_hash like '%${tokRaw.slice(0, 8)}%')::int raw from exally.app_invites where created_by='${adm.id}' and app='mahjong' and used_at is null and revoked_at is null and url_token = '${tokRaw}' and expires_at is null`);
    check('倉庫に1本・期限なし・生の字は url_token だけ（hash の欄には置かない）', inDb[0].n === 1 && inDb[0].raw === 0, JSON.stringify(inDb[0]));
    check('1本の行に「入った人 0人」・送る・写す・取り消す', /入った人 0人/.test(await page.textContent('#invites .invrow')) && (await page.locator('#invites [data-share], #invites [data-copy], #invites [data-revoke]').count()) === 3);
    await page.reload(); await page.waitForSelector('#panel:not(.hide)'); await page.click('#apps button[data-app="mahjong"]');
    await page.waitForSelector('#invites [data-url]');
    check('読み直しても同じ URL がまた出る', (await page.textContent('#invites [data-url]')) === iu);
    await page.screenshot({ path: path.join(OUT, `kanri-${bn}-shoutai.png`), fullPage: true });
    if (bn === 'chromium') {
      await page.click('#invites [data-copy]'); await page.waitForTimeout(300);
      check('写す＝クリップボードに URL', (await page.evaluate(() => navigator.clipboard.readText())) === iu);
    }
    const rv = page.locator('#invites [data-revoke]').first();
    check('取り消していない招待に「取り消す」', await rv.isVisible());
    await rv.click();
    await page.waitForFunction(() => /取り消し（新しくは入れません）/.test(document.getElementById('invites').textContent) && !document.querySelector('#invites [data-revoke]'), null, { timeout: 15000 }).catch(() => {});
    check('取り消した後は URL・送る・写すを出さない', (await page.locator('#invites [data-url], #invites [data-share], #invites [data-copy]').count()) === 0);
    const rvDb = (await sql(`select count(*) filter (where revoked_at is not null and url_token is null)::int r, count(*)::int n from exally.app_invites where created_by='${adm.id}'`))[0];
    check('取り消し＝倉庫も revoked・生の字も消える', rvDb.r === rvDb.n && rvDb.n >= 1, JSON.stringify(rvDb));
    await sql(`delete from exally.app_invite_uses where invite_id in (select id from exally.app_invites where created_by='${adm.id}'); delete from exally.app_invites where created_by='${adm.id}'`);

    // ★v8★ 招待の確かめ待ち：訳を出す・その人の行に印と「無料になりません」・［本人の物と確かめた］で倉庫に印
    const trTxt = await page.textContent('#tries');
    // 見切れ：招待の箱の中の物が箱の右をはみ出さない（280・390・440）
    const over = [];
    for (const w of [280, 375, 390, 440, 844]) {
      await page.setViewportSize({ width: w, height: w > 600 ? 390 : 844 }); // 844＝横向き
      await page.evaluate(() => new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r))));
      const o = await page.evaluate(() => { const box = document.getElementById('inviteBox').getBoundingClientRect(); return Array.from(document.querySelectorAll('#inviteBox *')).filter(e => e.offsetParent && e.getBoundingClientRect().right > box.right + 0.5).map(e => (e.id || e.tagName) + ':' + e.textContent.trim().slice(0, 10) + '@' + Math.round(e.getBoundingClientRect().right) + '>' + Math.round(box.right) + '/vw' + innerWidth); });
      if (o.length) over.push(w + '=' + o.slice(0, 3).join('|'));
      if (w === 280) await page.screenshot({ path: path.join(OUT, `kanri-${bn}-tries-280.png`), fullPage: true });
      // 数の箱の名（無料・有料・お試し・停止）が割れない・箱をはみ出さない（12-14 280 で「お試／し」に割れた）
      const cw = await page.evaluate(() => { const bs = Array.from(document.querySelectorAll('#counts b')); const keep = bs.map(e => e.textContent); const out = [];
        for (const n of [keep, bs.map(() => '12345')]) { bs.forEach((e, k) => { e.textContent = n[k]; });
          Array.from(document.querySelectorAll('#counts div')).forEach(d => { const t = d.firstChild; const r = document.createRange(); r.selectNodeContents(t);
            if (r.getClientRects().length > 1 || r.getBoundingClientRect().right > d.getBoundingClientRect().right + 0.5 || d.scrollWidth > d.clientWidth + 0.5 || d.getBoundingClientRect().right > document.documentElement.clientWidth - 16 + 0.5) out.push(d.textContent.trim()); }); }
        bs.forEach((e, k) => { e.textContent = keep[k]; }); return out; });
      if (cw.length) over.push(w + '=数の箱:' + cw.join('|'));
      // 選んだ製品の札が横の列の中で見えている（12-14 280 で麻雀の札が列の外に流れた）
      const tv = await page.evaluate(() => { const c = document.getElementById('apps'), b = c.querySelector('button[aria-pressed="true"]'); if (!b) return 'none'; const cr = c.getBoundingClientRect(), br = b.getBoundingClientRect(); return br.left >= cr.left - 0.5 && br.right <= cr.right + 0.5 && br.right <= document.documentElement.clientWidth + 0.5 ? '' : b.textContent + '@' + Math.round(br.left) + '-' + Math.round(br.right) + '/' + Math.round(cr.left) + '-' + Math.round(cr.right); });
      if (tv) over.push(w + '=選んだ札:' + tv);
    }
    await page.setViewportSize({ width: 390, height: 844 });
    check('招待の箱と数の箱＝280〜440・横向きで右にはみ出さない・数の名が割れない・選んだ札が見える', over.length === 0, JSON.stringify(over));
    check('確かめ待ち＝人と訳を出す', trTxt.includes('招待の確かめ待ち') && trTxt.includes(adm.email) && trTxt.includes('招待を使う前から、この人の麻雀の記録（入れたデータ・ファイル）が在ります'), trTxt.slice(0, 80));
    const myRow = page.locator('#list .row', { hasText: adm.email }).first();
    check('確かめ待ちの人の行＝印と「招待の確かめが済むまで無料になりません」', (await myRow.locator('.tag').allTextContents()).includes('招待の確かめ待ち') && (await myRow.textContent()).includes('招待の確かめが済むまで無料になりません'));
    await page.click(`#tries [data-ashiba-ok="${adm.id}"]`);
    await page.waitForFunction(() => /確かめ済み/.test(document.getElementById('tries').textContent), null, { timeout: 15000 }).catch(() => {});
    const [okDb] = await sql(`select count(*)::int n from exally.app_invite_tries where uid='${adm.id}' and app='mahjong' and ashiba_ok_at is not null and ashiba_ok_by='${adm.id}'`);
    check('［本人の物と確かめた］＝倉庫に ashiba_ok・釦が消える', okDb.n === 1 && !(await page.isVisible(`#tries [data-ashiba-ok="${adm.id}"]`)), JSON.stringify(okDb));

    // ★製品で並べる（司さん 11-20）★：Rakunally に本体と給与がまとまる・Exally とダイコメは行0でも出る・給料明細/請求書は出さない
    const names = (await page.locator('#apps button').allTextContents()).map(x => x.trim());
    check('製品の並び＝全部・Rakunally・Exally・ダイコメ・麻雀・Castally（給料明細・請求書は無い）', ['全部', 'Rakunally', 'Exally', 'ダイコメ', '麻雀', 'Castally'].every(n => names.includes(n)) && !names.some(n => /給料明細|請求書|^suite$|^payslip$/.test(n)), JSON.stringify(names));
    await page.click('#apps button[data-app="rakunally"]');
    const [dbRk] = await sql(`select count(*)::int n from exally.app_entitlements where app in ('suite','payslip')`);
    const nRk = await page.locator('#list .row').count();
    check('Rakunally の一覧＝倉庫の suite＋payslip の数', nRk === dbRk.n, `画面${nRk} 倉庫${dbRk.n}`);
    const subs = await page.locator('#list .row .sub').allTextContents();
    check('Rakunally の行に「Rakunally・本体」と「Rakunally・給与」', subs.some(t => t.startsWith('Rakunally・本体')) && subs.some(t => t.startsWith('Rakunally・給与')), JSON.stringify(subs.slice(0, 3)));
    check('着く先の無い製品＝招待を押せない', !(await page.isEnabled('#mkInvite')) && (await page.textContent('#inviteNote')).includes('Rakunally はまだ招待の着く所'));
    await page.click('#apps button[data-app="exally"]');
    const [dbEx] = await sql(`select count(*)::int n from exally.app_entitlements where app='exally'`);
    if (dbEx.n === 0) check('Exally が行0＝分ける途中の字を出す（黙って空にしない）', (await page.textContent('#list')).includes('Rakunally と分ける途中'));
    else check('Exally の一覧＝倉庫の exally の数', (await page.locator('#list .row').count()) === dbEx.n);
    // 検索で0の時は「分ける途中」を出さない（行0の訳と取り違えない）
    await page.click('#apps button[data-app="rakunally"]'); await page.fill('#q', 'zzz-あわない-zzz');
    check('検索で0＝訳ではなく「合う人はいません」', (await page.textContent('#list')).includes('合う人はいません'));
    await page.fill('#q', '');
    check('Rakunally・本体の字に Exally が出る（分け終わるまで suite を止めると Exally も止まる）', (await page.locator('#list .row .sub').allTextContents()).some(t => t.includes('Exally も今これで決まる')));
    await page.click('#apps button[data-app="daiko"]');
    check('ダイコメの一覧＝倉庫の daiko の数', (await page.locator('#list .row').count()) === (await sql(`select count(*)::int n from exally.app_entitlements where app='daiko'`))[0].n);

    // 押す所の高さ（字14px→36・16px→44）
    const hs = await page.evaluate(() => Array.from(document.querySelectorAll('button')).filter(b => b.offsetParent).map(b => ({ t: b.textContent.trim().slice(0, 8), h: Math.round(b.getBoundingClientRect().height), fs: parseFloat(getComputedStyle(b).fontSize) })));
    const bad = hs.filter(x => !((x.fs <= 14 && x.h >= 36) || (x.fs >= 16 && x.h >= 44) || (x.fs > 14 && x.fs < 16 && x.h >= 36)));
    check('ボタンの高さが字に合う', bad.length === 0, JSON.stringify(bad.slice(0, 5)));
    console.log('ボタン', JSON.stringify(hs.reduce((m, x) => { const k = x.fs + 'px→' + x.h; m[k] = (m[k] || 0) + 1; return m; }, {})));

    // ★v10★ 003 の前の倉庫（links・uses_list が無い＝PGRST202）でも落ちない・生の字の無い招待は「もう出せません」／他の誤りは黙らず字を出す
    const routed = new Set();
    const fake = (status, code) => async (rt) => { routed.add(rt.request().url().split('?')[0]); await rt.fulfill({ status, contentType: 'application/json', body: JSON.stringify({ code, message: 'e2e', details: null, hint: null }) }); };
    await sql(`insert into exally.app_invites (app, token_hash, created_by) values ('mahjong', encode(sha256(convert_to('e2e-old-${stamp}', 'UTF8')), 'hex'), '${adm.id}')`);
    await page.route('**/rest/v1/rpc/app_invite_links*', fake(404, 'PGRST202'));
    await page.route('**/rest/v1/rpc/app_invite_uses_list*', fake(404, 'PGRST202'));
    await page.reload(); await page.waitForSelector('#panel:not(.hide)'); await page.click('#apps button[data-app="mahjong"]');
    await page.waitForSelector('#invites .invrow');
    const oldTxt = await page.textContent('#invites');
    check('003 の前の倉庫でも一覧が出る・生の字の無い招待は「もう出せません」・URL を作らない', oldTxt.includes('このURLはもう出せません。取り消して作り直してください') && (await page.locator('#invites [data-url]').count()) === 0 && !/読めませんでした/.test(await page.textContent('#toast')), oldTxt.slice(0, 80));
    await page.unroute('**/rest/v1/rpc/app_invite_links*');
    await page.route('**/rest/v1/rpc/app_invite_links*', fake(500, 'XX000'));
    await page.reload(); await page.waitForSelector('#panel:not(.hide)');
    await page.waitForFunction(() => /読めませんでした/.test(document.getElementById('toast').textContent), null, { timeout: 15000 }).catch(() => {});
    check('関数が無い以外の誤りは黙らず「読めませんでした」', /読めませんでした/.test(await page.textContent('#toast')));
    await page.unroute('**/rest/v1/rpc/app_invite_links*'); await page.unroute('**/rest/v1/rpc/app_invite_uses_list*');
    await sql(`delete from exally.app_invites where created_by='${adm.id}'`);
    for (let i = bads.length - 1; i >= 0; i--) if (routed.has(bads[i].replace(/^\d+ /, ''))) bads.splice(i, 1);

    await page.click('#out2'); await page.waitForSelector('#login:not(.hide)');
    check('出る＝ログインに戻る', true);
    check('画面の誤り0', errs.length === 0, JSON.stringify(errs.slice(0, 3)));
    // 違うパスワードの1本＋準備の無い麻雀の招待作り（not_ready）の1本
    const want = [`400 ${URL_}/auth/v1/token?pw`].concat(mjReady.n === 0 ? [`400 ${URL_}/rest/v1/rpc/app_invite_create`] : []);
    check('400以上は違うパスワードの1本だけ', JSON.stringify(bads) === JSON.stringify(want), JSON.stringify(bads));
    await b.close();
  }
} catch (e) { ng++; console.log('✗ 落ちた', e.message); }
finally { await cleanup().catch(e => { ng++; console.log('✗ 片付け失敗', e.message); }); srv.close(); }
console.log(`結果 ✓${ok} ✗${ng}`);
process.exitCode = ng ? 1 : 0;
