/* kanri.js — 全アプリ共通の管理（司さんだけ）
 * ・パスワードで入る → exally_admins に自分の行が在る人だけ先へ
 * ・上でアプリを切り替え → 人ごとの plan（無料・有料・お試し・停止）を一覧で見て切り替える
 * ・招待URLを作る（1本を何人でも・期限なし・取り消すと新しくは入れない）→ 行ごとに 送る／写す・入った人の一覧
 * 倉庫の向き先は js/supa-config.js（名札）だけが持つ。
 * 一覧のアドレスは客の書いた字でなく auth.users から（rpc app_admin_list）。招待の印は app_invite_uses から（003 の前は app_invites）。
 */
(function () {
  'use strict';
  var $ = function (id) { return document.getElementById(id); };
  var CFG = window.SUPA || {};
  var sb = window.supabase.createClient(CFG.url, CFG.key);

  // ★並べるのは製品（司さん 11-20「給与明細と請求書は Rakunally と一緒」「Exally は別」）★
  //   apps＝その製品の行を持つ表の app の名。Rakunally の給与（kyuyo）は payslip の行を読む（rakually kyuyo/js/store.js）。
  //   suite は今 Rakunally と Exally が両方読んでいる＝司さんの決めで分ける（Exally は exally の行へ移る・各席の直し）。
  //   ★分け終わるまで suite を止めると Exally も止まる＝本体の字と止める時の確かめに Exally を出す★
  //   invoice＝請求書の門が付く時の名（rakually seikyu/js/auth.js:11・今は読み書き0）。
  //   note＝その製品の行が0本の時に出す訳（検索で0の時は出さない・黙って空にしない）。
  var PRODUCTS = [
    { key: 'rakunally', name: 'Rakunally', apps: ['suite', 'payslip', 'invoice'], part: { suite: '本体（Exally も今これで決まる）', payslip: '給与', invoice: '請求書' } },
    { key: 'exally', name: 'Exally', apps: ['exally'], note: 'Exally の権利は Rakunally と分ける途中です（今は Rakunally の「本体」の行で決まっています）。' },
    { key: 'daiko', name: 'ダイコメ', apps: ['daiko'], note: 'ダイコメはまだこの表で使える・使えないを決めていません（招待の無料が入ると行ができます）。' },
    { key: 'mahjong', name: '麻雀', apps: ['mahjong'] },
    { key: 'nomiya', name: 'Castally', apps: ['nomiya'] }
  ];
  function prodOf(app) { return PRODUCTS.filter(function (p) { return p.apps.indexOf(app) >= 0; })[0] || null; }
  function prodByKey(k) { return PRODUCTS.filter(function (p) { return p.key === k; })[0] || null; }
  // 行の app の名 → 画面の名（Rakunally の中は「Rakunally・給与」の形・知らない名は字のまま）
  function label(app) { var p = prodOf(app); return p ? p.name + (p.part && p.part[app] ? '・' + p.part[app] : '') : app; }
  // 招待の着く先は表の app の名で引く（製品に app が1つの時だけ招待できる）
  function inviteApp(k) { var p = prodByKey(k); return p ? (p.apps.length === 1 ? p.apps[0] : '') : k; }
  var PLANS = [['free', '無料'], ['paid', '有料'], ['trial', 'お試し'], ['disabled', '停止']];
  var PAGE = 500;

  var rows = [], invites = [], tries = [], cur = '', me = '';
  // v10：招待の生の字（取り消していない物）と入った人。003 の前の倉庫は関数が無い＝空（それ以外の誤りは止めて字を出す）
  var links = {}, uses = [], made = {};
  // 招待の確かめ待ち（claim が止めた訳）＝この (app, uid) は直に無料にしても claim を通すまで無料にならない
  var TRY_WHY = { need_clean_ashiba: '招待を使う前から、この人の{app}の記録（入れたデータ・ファイル）が在ります', not_ready_ashiba: '{app}の記録を数える仕組みが動きませんでした', need_clean_mfa: '二段階の確かめが付いている', need_clean_identity: 'メール以外の入口が付いている', need_clean_change: 'アドレス・電話の変更が確かめ待ち' };
  function tryOf(id, app) { return tries.filter(function (t) { return t.uid === id && t.app === app; })[0]; }
  // お試し・停止へ下げるのは2回押し（5秒）＝持ち主の行を1回で止めるとその端末が業務を始められなくなる（ダイコメ 11-20 の注）
  var DOWN = { trial: 1, disabled: 1 }, ARM_MS = 5000, arm = null;

  function esc(s) { return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) { return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]; }); }
  function ymd(t) { if (!t) return ''; var d = new Date(t); return d.getFullYear() + '/' + (d.getMonth() + 1) + '/' + d.getDate(); }
  var toastT = null;
  function toast(m, ms) { var t = $('toast'); t.textContent = m; t.classList.add('show'); clearTimeout(toastT); toastT = setTimeout(function () { t.classList.remove('show'); }, ms || 2000); }
  function show(id) { ['login', 'denied', 'panel'].forEach(function (x) { $(x).classList.toggle('hide', x !== id); }); }

  // 倉庫を読み切る：件数（count exact）に届くまで送る。1ページの長さで終わりを決めない。
  async function readAll(mk) {
    var got = [], total = null;
    for (var from = 0; ; from += PAGE) {
      var r = await mk(from, from + PAGE - 1);
      if (r.error) throw r.error;
      if (total === null) total = r.count;
      got = got.concat(r.data || []);
      if (total === null || total === undefined) throw new Error('件数が読めない');
      if (got.length >= total) break;
      if (!r.data || r.data.length === 0) throw new Error('途中で読めなくなった（' + got.length + '/' + total + '）');
    }
    return got;
  }

  // 無いかもしれない関数（003 の前）を読む：「関数が無い」（PGRST202・42883）だけ空にする
  async function readOpt(name) {
    try { return await readAll(function (a, b) { return sb.rpc(name, {}, { count: 'exact' }).range(a, b); }); }
    catch (e) { if (e && (e.code === 'PGRST202' || e.code === '42883')) return []; throw e; }
  }
  function inviteUrlOf(i) {
    var t = made[i.id] || links[i.id], base = CFG.invite && CFG.invite[i.app];
    return (!i.revoked_at && base && /^[0-9a-f]{64}$/.test(t || '')) ? base + '#invite=' + t : '';
  }

  // ── 入る ──
  $('signin').onclick = async function () {
    $('loginErr').textContent = '';
    var r = await sb.auth.signInWithPassword({ email: $('email').value.trim(), password: $('pw').value });
    if (r.error) { $('loginErr').textContent = '入れませんでした。アドレスとパスワードを確かめてください。'; return; }
    start();
  };
  async function out() { await sb.auth.signOut(); show('login'); }
  $('out1').onclick = out; $('out2').onclick = out;

  async function start() {
    var u = (await sb.auth.getUser()).data.user;
    if (!u) { show('login'); return; }
    me = u.id;
    var a = await sb.from('exally_admins').select('account_id').eq('account_id', u.id).maybeSingle();
    if (a.error || !a.data) { show('denied'); return; }
    show('panel');
    await load();
  }

  async function load() {
    try {
      rows = await readAll(function (a, b) { return sb.rpc('app_admin_list', {}, { count: 'exact' }).range(a, b); });
      invites = await readAll(function (a, b) { return sb.rpc('app_invite_list', {}, { count: 'exact' }).range(a, b); });
      tries = await readAll(function (a, b) { return sb.rpc('app_invite_tries_list', {}, { count: 'exact' }).range(a, b); });
      links = {}; (await readOpt('app_invite_links')).forEach(function (l) { links[l.id] = l.url_token; });
      uses = await readOpt('app_invite_uses_list');
    } catch (e) { toast('読めませんでした：' + (e.message || e)); return; }
    drawApps(); draw();
  }

  // 製品は行が0本でも全部出す・どの製品にも入らない app の名は字のまま後ろに足す
  function appsInUse() {
    var list = PRODUCTS.map(function (p) { return p.key; }), extra = {};
    Object.keys(CFG.invite || {}).concat(rows.map(function (r) { return r.app; })).forEach(function (a) { if (!prodOf(a) && !prodByKey(a)) extra[a] = 1; });
    return list.concat(Object.keys(extra));
  }
  function inCur(app) { if (!cur) return true; var p = prodByKey(cur); return p ? p.apps.indexOf(app) >= 0 : app === cur; }
  function curName() { var p = prodByKey(cur); return p ? p.name : cur; }

  function drawApps() {
    var list = [''].concat(appsInUse());
    var keep = $('apps').scrollLeft;
    $('apps').innerHTML = list.map(function (k) {
      return '<button type="button" data-app="' + esc(k) + '" aria-pressed="' + (k === cur) + '">' + esc(k ? (prodByKey(k) ? prodByKey(k).name : k) : '全部') + '</button>';
    }).join('');
    Array.prototype.forEach.call($('apps').querySelectorAll('button'), function (b) {
      b.onclick = function () { cur = b.getAttribute('data-app'); drawApps(); draw(); };
    });
    $('apps').scrollLeft = keep;
    showCurTab();
  }
  // 選んだ製品の札を横に動く列の見える所へ寄せる（作り直しで位置が0に戻る・回転や幅の変化でも外へ出さない）
  function showCurTab() {
    var c = $('apps'), b = c.querySelector('button[aria-pressed="true"]');
    if (!b) return;
    var cr = c.getBoundingClientRect(), br = b.getBoundingClientRect(), pad = 8;
    if (br.left < cr.left) c.scrollLeft -= (cr.left - br.left) + pad;
    else if (br.right > cr.right) c.scrollLeft += (br.right - cr.right) + pad;
  }
  window.addEventListener('resize', showCurTab);

  function draw() {
    var mine = rows.filter(function (r) { return inCur(r.app); });
    // 数
    $('counts').innerHTML = PLANS.map(function (p) {
      var n = mine.filter(function (r) { return r.plan === p[0]; }).length;
      return '<div>' + p[1] + '<b>' + n + '</b></div>';
    }).join('');
    // 招待
    var ia = cur ? inviteApp(cur) : '';
    var base = ia && CFG.invite && CFG.invite[ia];
    $('inviteBox').classList.toggle('hide', !cur);
    $('mkInvite').disabled = !base;
    $('inviteNote').textContent = !cur ? '' : (base ? 'このURLを送ると、受け取った人は何人でも' + curName() + 'をずっと無料で使えます。止めたい時は［取り消す］。' : curName() + ' はまだ招待の着く所がありません。');
    var inv = cur ? invites.filter(function (i) { return inCur(i.app); }) : [];
    $('invites').innerHTML = inv.map(function (i) {
      var who = uses.filter(function (u) { return u.invite_id === i.id; }).map(function (u) { return u.email; });
      if (!who.length && i.used_email) who = [i.used_email];
      var url = inviteUrlOf(i), id = esc(i.id), body;
      if (i.revoked_at) body = '<div class="inv-st">取り消し（新しくは入れません）</div>';
      else if (url) body = '<div class="inv-url" data-url="' + id + '">' + esc(url) + '</div><div class="seg">'
        + '<button class="btn-sub" type="button" data-share="' + id + '">送る</button>'
        + '<button class="btn-sub" type="button" data-copy="' + id + '">写す</button>'
        + '<button class="btn-sub" type="button" data-revoke="' + id + '">取り消す</button></div>';
      else body = '<div class="inv-st">このURLはもう出せません。取り消して作り直してください</div><div class="seg">'
        + '<button class="btn-sub" type="button" data-revoke="' + id + '">取り消す</button></div>';
      return '<div class="invrow" data-inv="' + id + '"><div>' + ymd(i.created_at) + '・入った人 ' + who.length + '人</div>' + body
        + (who.length ? '<ul class="inv-who">' + who.map(function (m) { return '<li>' + esc(m) + '</li>'; }).join('') + '</ul>' : '') + '</div>';
    }).join('');
    function urlById(id) { var i = invites.filter(function (x) { return x.id === id; })[0]; return i ? inviteUrlOf(i) : ''; }
    Array.prototype.forEach.call($('invites').querySelectorAll('[data-share]'), function (b) {
      b.onclick = async function () {
        var u = urlById(b.getAttribute('data-share')); if (!u) return;
        if (navigator.share) { try { await navigator.share({ text: curName() + 'の招待です', url: u }); } catch (e) { /* 閉じただけ */ } }
        else copyUrl(u);
      };
    });
    Array.prototype.forEach.call($('invites').querySelectorAll('[data-copy]'), function (b) {
      b.onclick = function () { var u = urlById(b.getAttribute('data-copy')); if (u) copyUrl(u); };
    });
    var tr = cur ? tries.filter(function (t) { return inCur(t.app); }) : [];
    $('tries').innerHTML = tr.length ? '<h3>招待の確かめ待ち</h3>' + tr.map(function (t) {
      var ok = /ashiba/.test(t.reason) && !t.ashiba_ok_at ? '<button class="btn-sub" type="button" data-ashiba-ok="' + esc(t.uid) + '" data-app="' + esc(t.app) + '">本人の物と確かめた</button>' : '';
      return '<div class="inv" data-try="' + esc(t.uid) + '"><span>' + esc(t.email || '') + '・' + esc((TRY_WHY[t.reason] || t.reason).replace('{app}', label(t.app))) + (t.ashiba_ok_at ? '・確かめ済み（本人がもう一度受けると無料）' : '') + '</span>' + ok + '</div>';
    }).join('') : '';
    Array.prototype.forEach.call($('tries').querySelectorAll('[data-ashiba-ok]'), function (b) {
      b.onclick = async function () {
        b.disabled = true;
        var r = await sb.rpc('app_invite_ashiba_ok', { p_app: b.getAttribute('data-app'), p_uid: b.getAttribute('data-ashiba-ok') });
        if (r.error || r.data !== true) { toast('変えられませんでした'); b.disabled = false; return; }
        toast('確かめ済みにしました。本人が招待をもう一度受けると無料になります', 4000); load();
      };
    });
    Array.prototype.forEach.call($('invites').querySelectorAll('[data-revoke]'), function (b) {
      b.onclick = async function () {
        b.disabled = true;
        var r = await sb.rpc('app_invite_revoke', { p_id: b.getAttribute('data-revoke') });
        if (r.error || r.data !== true) { toast('取り消せませんでした'); b.disabled = false; return; }
        delete made[b.getAttribute('data-revoke')];
        toast('取り消しました。もう入った人は無料のままです', 3000); load();
      };
    });
    // 人
    var q = $('q').value.trim().toLowerCase();
    var shown = mine.filter(function (r) { return !q || String(r.email || '').toLowerCase().indexOf(q) >= 0; });
    $('list').innerHTML = shown.length ? shown.map(function (r) {
      var seg = PLANS.map(function (p) {
        return '<button type="button" data-plan="' + p[0] + '" aria-pressed="' + (r.plan === p[0]) + '" data-id="' + esc(r.account_id) + '" data-app="' + esc(r.app) + '">' + p[1] + '</button>';
      }).join('');
      return '<div class="row"><div class="who">' + esc(r.email || '（アドレス無し）') + (r.account_id === me ? '<span class="tag">自分</span>' : '') + (r.invited ? '<span class="tag">招待</span>' : '') + (r.is_anonymous ? '<span class="tag">匿名</span>' : '') + (tryOf(r.account_id, r.app) ? '<span class="tag">招待の確かめ待ち</span>' : '') + '</div>'
        + '<div class="sub">' + esc(label(r.app)) + '・' + ymd(r.created_at) + 'から' + (r.expires_at ? '・' + ymd(r.expires_at) + 'まで' : '') + '</div>'
        + '<div class="seg">' + seg + '</div>' + (tryOf(r.account_id, r.app) ? '<div class="err">招待の確かめが済むまで無料になりません</div>' : '') + '</div>';
    }).join('') : '<p class="sub">' + esc((!mine.length && cur && prodByKey(cur) && prodByKey(cur).note) || (mine.length ? '合う人はいません。' : 'まだ誰もいません。')) + '</p>';
    Array.prototype.forEach.call($('list').querySelectorAll('.seg button'), function (b) {
      b.onclick = function () {
        var id = b.getAttribute('data-id'), app = b.getAttribute('data-app'), plan = b.getAttribute('data-plan');
        var now = rows.filter(function (x) { return x.account_id === id && x.app === app; })[0];
        if (now && now.plan === plan) return;
        if (DOWN[plan]) {
          var key = id + '|' + app + '|' + plan;
          if (!arm || arm.key !== key || Date.now() - arm.t > ARM_MS) {
            arm = { key: key, t: Date.now() };
            Array.prototype.forEach.call($('list').querySelectorAll('.arm'), function (x) { x.classList.remove('arm'); });
            b.classList.add('arm');
            var pn = PLANS.filter(function (p) { return p[0] === plan; })[0][1];
            toast((id === me ? '自分の' + label(app) + 'を' + pn + 'にすると、その端末で業務を始められなくなります。' : label(app) + 'を' + pn + 'にします。') + (app === 'suite' ? '★Exally もこの人は使えなくなります（今は同じ権利）。' : '') + 'もう一度押すと変えます', ARM_MS);
            return;
          }
          arm = null;
        }
        setPlan(id, app, plan, b);
      };
    });
  }
  $('q').oninput = draw;

  async function setPlan(id, app, plan, btn) {
    btn.disabled = true;
    var r = await sb.from('exally_entitlements').update({ plan: plan, updated_at: new Date().toISOString() })
      .eq('account_id', id).eq('app', app).select('account_id');
    // 0行の update は「変えた」と言わない
    if (r.error || !r.data || r.data.length !== 1) { toast('変えられませんでした'); btn.disabled = false; return; }
    rows.forEach(function (x) { if (x.account_id === id && x.app === app) x.plan = plan; });
    toast(label(app) + 'を' + PLANS.filter(function (p) { return p[0] === plan; })[0][1] + 'にしました');
    draw();
  }

  // ── 招待 ──
  async function copyUrl(u) {
    try { await navigator.clipboard.writeText(u); toast('写しました'); } catch (e) { toast('写せませんでした'); }
  }
  $('mkInvite').onclick = async function () {
    var ia = inviteApp(cur), base = ia && CFG.invite && CFG.invite[ia];
    if (!base) return;
    $('mkInvite').disabled = true;
    var r = await sb.rpc('app_invite_create', { p_app: ia });
    $('mkInvite').disabled = false;
    if (r.error && /not_ready/.test(r.error.message || '')) { toast(curName() + ' はまだ招待の準備（アプリ側の確かめ）が済んでいません', 4000); return; }
    if (r.error || !r.data || !r.data.token) { toast('作れませんでした'); return; }
    made[r.data.id] = r.data.token;
    invites.unshift({ id: r.data.id, app: ia, created_at: new Date().toISOString(), expires_at: r.data.expires_at, revoked_at: null });
    draw();
    toast('招待URLを作りました');
  };

  sb.auth.getSession().then(function (s) { if (s.data.session) start(); else show('login'); });
})();
