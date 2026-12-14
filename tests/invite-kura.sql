-- tests/invite-kura.sql — 招待の無料 v8＋v10（docs/shotai-v8.md・docs/shotai-v10.md・supabase/002・003）を テスト倉庫（khaw）で 1つの取引の中で試す。
-- 最後に わざと raise exception で 結果を返す＝取引ごと巻き戻る（倉庫に何も残らない＝人・セッション・関数・表の直しも全部戻る）。
-- 走らせ方: node scripts/kura-shiken.mjs tests/invite-kura.sql 36
do $$
declare
  v_admin uuid; v_admin_mail text;
  u1 uuid; m1 text; u2 uuid; m2 text; u3 uuid; m3 text; u4 uuid; m4 text; u5 uuid; m5 text; u6 uuid; m6 text;
  s1 uuid; s2 uuid; s3 uuid; s4 uuid; s5 uuid; s6 uuid; sx uuid;
  t jsonb; tok text; tok2 text; tok3 text; tok4 text; v_inv4 uuid; r jsonb; ok int := 0; ng int := 0; log text := '';
  b boolean; n int; e text;
begin
  select a.account_id, u.email into v_admin, v_admin_mail from exally.app_admins a join auth.users u on u.id = a.account_id limit 1;
  select id, email into u1, m1 from auth.users where email is not null and coalesce(is_anonymous,false)=false and nullif(phone,'') is null and id not in (select account_id from exally.app_admins) order by created_at limit 1 offset 0;
  select id, email into u2, m2 from auth.users where email is not null and coalesce(is_anonymous,false)=false and nullif(phone,'') is null and id not in (select account_id from exally.app_admins) order by created_at limit 1 offset 1;
  select id, email into u3, m3 from auth.users where email is not null and coalesce(is_anonymous,false)=false and nullif(phone,'') is null and id not in (select account_id from exally.app_admins) order by created_at limit 1 offset 2;
  select id, email into u4, m4 from auth.users where email is not null and coalesce(is_anonymous,false)=false and nullif(phone,'') is null and id not in (select account_id from exally.app_admins) order by created_at limit 1 offset 3;
  select id, email into u5, m5 from auth.users where email is not null and coalesce(is_anonymous,false)=false and nullif(phone,'') is null and id not in (select account_id from exally.app_admins) order by created_at limit 1 offset 4;
  select id, email into u6, m6 from auth.users where email is not null and coalesce(is_anonymous,false)=false and nullif(phone,'') is null and id not in (select account_id from exally.app_admins) order by created_at limit 1 offset 5;
  if u6 is null or v_admin is null then raise exception 'KEKKA ok=0 ng=1 : 試しの人が6人＋管理者おらん'; end if;

  -- 小道具：jwt を切り替える／セッションを作る
  execute $q$create function pg_temp.jw(u uuid, m text, meth text, ago int, sid uuid) returns void language plpgsql as $f$
    begin perform set_config('request.jwt.claims', jsonb_build_object('sub',u,'email',m,'role','authenticated','session_id',sid,
      'amr',jsonb_build_array(jsonb_build_object('method',meth,'timestamp',extract(epoch from now())::bigint - ago)))::text, true); end $f$ $q$;
  execute $q$create function pg_temp.sess(u uuid) returns uuid language plpgsql as $f$
    declare v uuid := gen_random_uuid(); begin insert into auth.sessions (id, user_id, created_at, updated_at) values (v, u, now(), now()); return v; end $f$ $q$;
  execute $q$create function pg_temp.nu(tk text) returns int language sql as $f$ select count(*)::int from exally.app_invite_uses x join exally.app_invites i on i.id = x.invite_id where i.token_hash = encode(sha256(convert_to(tk,'UTF8')),'hex') $f$ $q$;
  execute $q$create function pg_temp.q(j jsonb) returns text language sql as $f$ select translate(coalesce(j::text,'null'),'"','~') $f$ $q$;

  -- 試しの人を揃える（取引の中だけ）：パスワード pw-N・15秒より前に動いた・セッションは1本ずつ・変更待ち／mfa／他の入口なし
  update auth.users set encrypted_password = extensions.crypt('pw-' || left(id::text, 4), extensions.gen_salt('bf', 4)),
         updated_at = now() - interval '1 hour', email_change = '', phone_change = '', email_change_token_new = '', email_change_token_current = ''
   where id in (u1, u2, u3, u4, u5, u6);
  delete from auth.sessions where user_id in (u1, u2, u3, u4, u5, u6);
  delete from auth.mfa_factors where user_id in (u1, u2, u3, u4, u5, u6);
  delete from auth.identities where user_id in (u1, u2, u3, u4, u5, u6) and provider <> 'email';
  delete from auth.one_time_tokens where user_id in (u1, u2, u3, u4, u5, u6);
  delete from public.exally_entitlements where account_id in (u1, u2, u3, u4, u5, u6) and app like 'kanri_shiken%';
  s1 := pg_temp.sess(u1); s2 := pg_temp.sess(u2); s3 := pg_temp.sess(u3); s4 := pg_temp.sess(u4); s5 := pg_temp.sess(u5); s6 := pg_temp.sess(u6);

  -- 足場を数える関数（試しの app 用）
  execute 'create table public.kanri_shiken_ashiba_t (owner uuid)';
  execute $q$create function public.kanri_shiken_ashiba(p uuid) returns int language sql stable as $f$ select count(*)::int from public.kanri_shiken_ashiba_t where owner = p $f$ $q$;
  execute $q$create function public.kanri_shiken_boom(p uuid) returns int language plpgsql as $f$ begin raise exception 'boom'; end $f$ $q$;
  execute $q$create function public.kanri_shiken_katachi(p text) returns int language sql as $f$ select 0 $f$ $q$;

  -- ① 管理者でない人は作れない・登録できない
  perform pg_temp.jw(u1, m1, 'otp', 0, s1);
  b := true;
  begin perform public.app_invite_create('kanri_shiken'); b := false; exception when insufficient_privilege then null; end;
  begin perform public.app_invite_app_set('kanri_shiken', 'public.kanri_shiken_ashiba(uuid)'::regprocedure, 'x'); b := false; exception when insufficient_privilege then null; end;
  if b then ok := ok + 1; log := log || ' ✓①'; else ng := ng + 1; log := log || ' ✗①'; end if;

  -- ② 登録の無い app は作れない（not_ready）・形の違う足場の関数は登録できない
  perform pg_temp.jw(v_admin, v_admin_mail, 'password', 0, null);
  b := true;
  begin perform public.app_invite_create('kanri_shiken'); b := false; exception when others then b := b and sqlerrm = 'not_ready'; end;
  begin perform public.app_invite_app_set('kanri_shiken', 'public.kanri_shiken_katachi(text)'::regprocedure, 'x'); b := false; exception when invalid_parameter_value then null; end;
  begin perform public.app_invite_app_set('kanri_shiken', 'public.kanri_shiken_ashiba(uuid)'::regprocedure, ''); b := false; exception when invalid_parameter_value then null; end;
  if b then ok := ok + 1; log := log || ' ✓②'; else ng := ng + 1; log := log || ' ✗②'; end if;

  -- ③ 登録すれば作れる（字は64桁・倉庫は hash だけ）
  b := public.app_invite_app_set('kanri_shiken', 'public.kanri_shiken_ashiba(uuid)'::regprocedure, 'test: ①②③ 済み');
  b := b and public.app_invite_app_set('kanri_shiken3', 'public.kanri_shiken_boom(uuid)'::regprocedure, 'test: 足場が落ちる');
  t := public.app_invite_create('kanri_shiken'); tok := t->>'token';
  tok2 := (public.app_invite_create('kanri_shiken'))->>'token';
  if b and tok ~ '^[0-9a-f]{64}$' and not exists (select 1 from exally.app_invites where token_hash = tok) then ok := ok + 1; log := log || ' ✓③'; else ng := ng + 1; log := log || ' ✗③'; end if;

  -- ④ need_otp：パスワードの入り方／2時間前の otp／email_change・recovery／jwt のアドレス違い／ログイン無し
  b := true;
  perform pg_temp.jw(u1, m1, 'password', 0, s1);      b := b and (public.app_invite_claim(tok, 'pw-' || left(u1::text,4)))->>'reason' = 'need_otp';
  perform pg_temp.jw(u1, m1, 'otp', 7200, s1);        b := b and (public.app_invite_claim(tok, 'pw-' || left(u1::text,4)))->>'reason' = 'need_otp';
  perform pg_temp.jw(u1, m1, 'email_change', 0, s1);  b := b and (public.app_invite_claim(tok, 'pw-' || left(u1::text,4)))->>'reason' = 'need_otp';
  perform pg_temp.jw(u1, m1, 'recovery', 0, s1);      b := b and (public.app_invite_claim(tok, 'pw-' || left(u1::text,4)))->>'reason' = 'need_otp';
  perform pg_temp.jw(u1, 'zz-' || m1, 'otp', 0, s1);  b := b and (public.app_invite_claim(tok, 'pw-' || left(u1::text,4)))->>'reason' = 'need_otp';
  perform set_config('request.jwt.claims', '{"role":"authenticated"}', true);
  b := b and (public.app_invite_claim(tok, 'x'))->>'reason' = 'need_otp';
  if b and pg_temp.nu(tok) = 0 then ok := ok + 1; log := log || ' ✓④'; else ng := ng + 1; log := log || ' ✗④'; end if;

  -- ⑤ 消えたセッション（auth.sessions に無い・別の人の・期限切れ）の JWT は need_otp（止め2）
  b := true;
  perform pg_temp.jw(u1, m1, 'otp', 0, gen_random_uuid()); b := b and (public.app_invite_claim(tok, 'pw-' || left(u1::text,4)))->>'reason' = 'need_otp';
  perform pg_temp.jw(u1, m1, 'otp', 0, s2);                b := b and (public.app_invite_claim(tok, 'pw-' || left(u1::text,4)))->>'reason' = 'need_otp';
  perform pg_temp.jw(u1, m1, 'otp', 0, null);              b := b and (public.app_invite_claim(tok, 'pw-' || left(u1::text,4)))->>'reason' = 'need_otp';
  update auth.sessions set not_after = now() - interval '1 second' where id = s1;
  perform pg_temp.jw(u1, m1, 'otp', 0, s1);                b := b and (public.app_invite_claim(tok, 'pw-' || left(u1::text,4)))->>'reason' = 'need_otp';
  update auth.sessions set not_after = null where id = s1;
  if b then ok := ok + 1; log := log || ' ✓⑤'; else ng := ng + 1; log := log || ' ✗⑤'; end if;

  -- ⑥ 字の形が違う・無い字は bad
  perform pg_temp.jw(u1, m1, 'otp', 0, s1);
  if (public.app_invite_claim('abc', 'x'))->>'reason' = 'bad' and (public.app_invite_claim(repeat('0', 64), 'x'))->>'reason' = 'bad' and (public.app_invite_claim(null, 'x'))->>'reason' = 'bad'
  then ok := ok + 1; log := log || ' ✓⑥'; else ng := ng + 1; log := log || ' ✗⑥'; end if;

  -- ⑦ パスワード違い・空は need_password（招待は減らない・tries も書かない）
  r := public.app_invite_claim(tok, 'chigau');
  b := r->>'reason' = 'need_password' and (public.app_invite_claim(tok, null))->>'reason' = 'need_password';
  if b and not exists (select 1 from exally.app_invite_tries where uid = u1) then ok := ok + 1; log := log || ' ✓⑦'; else ng := ng + 1; log := log || ' ✗⑦' || pg_temp.q(r); end if;

  -- ⑧ 15秒以内に動いた人は wait（sec つき）
  update auth.users set updated_at = now() - interval '5 seconds' where id = u1;
  r := public.app_invite_claim(tok, 'pw-' || left(u1::text,4));
  update auth.users set updated_at = now() - interval '1 hour' where id = u1;
  if r->>'reason' = 'wait' and (r->>'sec')::int between 9 and 11 then ok := ok + 1; log := log || ' ✓⑧'; else ng := ng + 1; log := log || ' ✗⑧' || pg_temp.q(r); end if;

  -- ⑨ 今以外のセッションが在れば need_signout
  sx := pg_temp.sess(u1);
  r := public.app_invite_claim(tok, 'pw-' || left(u1::text,4));
  delete from auth.sessions where id = sx;
  if r->>'reason' = 'need_signout' then ok := ok + 1; log := log || ' ✓⑨'; else ng := ng + 1; log := log || ' ✗⑨' || pg_temp.q(r); end if;

  -- ⑩ 確かめ待ちのメール変更が在れば need_clean・tries に need_clean_change（招待は減らない）
  update auth.users set email_change = 'yoko-' || m1, email_change_token_new = 'abc' where id = u1;
  r := public.app_invite_claim(tok, 'pw-' || left(u1::text,4));
  b := r->>'reason' = 'need_clean' and exists (select 1 from exally.app_invite_tries where app = 'kanri_shiken' and uid = u1 and reason = 'need_clean_change');
  update auth.users set email_change = '', email_change_token_new = '' where id = u1;
  -- one_time_tokens の変更待ちだけでも止まる
  insert into auth.one_time_tokens (id, user_id, token_type, token_hash, relates_to, created_at, updated_at) values (gen_random_uuid(), u1, 'email_change_token_new', 'h', m1, now(), now());
  b := b and (public.app_invite_claim(tok, 'pw-' || left(u1::text,4)))->>'reason' = 'need_clean';
  delete from auth.one_time_tokens where user_id = u1;
  if b and pg_temp.nu(tok) = 0 then ok := ok + 1; log := log || ' ✓⑩'; else ng := ng + 1; log := log || ' ✗⑩' || pg_temp.q(r); end if;

  -- ⑪ 全部通れば free（行の無い所から）・uses に (uid, email, claim_session)・tries の行は消える
  r := public.app_invite_claim(tok, 'pw-' || left(u1::text,4));
  if r->>'ok' = 'true' and r->>'plan' = 'free'
     and exists (select 1 from public.exally_entitlements where account_id = u1 and app = 'kanri_shiken' and plan = 'free' and expires_at is null)
     and exists (select 1 from exally.app_invite_uses where uid = u1 and app = 'kanri_shiken' and email = lower(m1) and claim_session = s1) and pg_temp.nu(tok) = 1
     and not exists (select 1 from exally.app_invite_tries where uid = u1)
  then ok := ok + 1; log := log || ' ✓⑪'; else ng := ng + 1; log := log || ' ✗⑪' || pg_temp.q(r); end if;

  -- ⑫ ★穴の直し★ 招待で無料になった人がパスワードで入り直しても無料のまま（生きたセッション）
  perform pg_temp.jw(u1, m1, 'password', 0, s1);
  b := public.app_is_free('kanri_shiken');
  perform pg_temp.jw(u1, m1, 'password', 86400, s1);
  b := b and public.app_is_free('kanri_shiken');
  if b then ok := ok + 1; log := log || ' ✓⑫'; else ng := ng + 1; log := log || ' ✗⑫'; end if;

  -- ⑬ 消えたセッション・別アドレス・電話が付いた は false（電話を外せば戻る）
  perform pg_temp.jw(u1, m1, 'password', 0, gen_random_uuid()); b := not public.app_is_free('kanri_shiken');
  perform pg_temp.jw(u1, 'other-' || m1, 'otp', 0, s1);          b := b and not public.app_is_free('kanri_shiken');
  perform pg_temp.jw(u1, m1, 'otp', 0, s1);
  update auth.users set phone = '819000000000' where id = u1;   b := b and not public.app_is_free('kanri_shiken');
  update auth.users set phone = null where id = u1;             b := b and public.app_is_free('kanri_shiken');
  perform set_config('request.jwt.claims', '{"role":"anon"}', true); b := b and public.app_is_free('kanri_shiken') is false;
  if b then ok := ok + 1; log := log || ' ✓⑬'; else ng := ng + 1; log := log || ' ✗⑬'; end if;

  -- ⑭ v10：使った字でも used で止まらない（2人目はパスワードの確かめまで進む・パスワード違いは need_password・権利なし）
  perform pg_temp.jw(u2, m2, 'otp', 0, s2);
  r := public.app_invite_claim(tok, 'chigau');
  if r->>'reason' = 'need_password' and not exists (select 1 from public.exally_entitlements where account_id = u2 and app = 'kanri_shiken') then ok := ok + 1; log := log || ' ✓⑭'; else ng := ng + 1; log := log || ' ✗⑭' || pg_temp.q(r); end if;

  -- ⑮ 止めた人は stopped・有料の人は already paid（どちらも招待は減らない・tries も書かない・権利そのまま）
  insert into public.exally_entitlements (account_id, app, plan) values (u2, 'kanri_shiken', 'disabled');
  r := public.app_invite_claim(tok2, 'chigau');
  b := r->>'reason' = 'stopped';
  insert into public.exally_entitlements (account_id, app, plan) values (u3, 'kanri_shiken', 'paid');
  insert into public.kanri_shiken_ashiba_t values (u3);
  perform pg_temp.jw(u3, m3, 'magiclink', 0, s3);
  r := public.app_invite_claim(tok2, 'chigau');
  b := b and r->>'already' = 'paid';
  if b and exists (select 1 from public.exally_entitlements where account_id = u2 and app = 'kanri_shiken' and plan = 'disabled')
     and exists (select 1 from public.exally_entitlements where account_id = u3 and app = 'kanri_shiken' and plan = 'paid')
     and pg_temp.nu(tok2) = 0
     and not exists (select 1 from exally.app_invite_tries where uid in (u2, u3))
  then ok := ok + 1; log := log || ' ✓⑮'; else ng := ng + 1; log := log || ' ✗⑮' || pg_temp.q(r); end if;

  -- ⑯ ★v6 止め★ 足場の在る今の無料客が招待を踏んでも already free・tries を書かない・パスワードで入っても無料のまま
  insert into public.exally_entitlements (account_id, app, plan) values (u4, 'kanri_shiken', 'free');
  insert into public.kanri_shiken_ashiba_t values (u4);
  perform pg_temp.jw(u4, m4, 'otp', 0, s4);
  r := public.app_invite_claim(tok2, 'chigau');
  perform pg_temp.jw(u4, m4, 'password', 0, s4);
  if r->>'already' = 'free' and not exists (select 1 from exally.app_invite_tries where uid = u4) and public.app_is_free('kanri_shiken')
     and pg_temp.nu(tok2) = 0
  then ok := ok + 1; log := log || ' ✓⑯'; else ng := ng + 1; log := log || ' ✗⑯' || pg_temp.q(r); end if;

  -- ⑰ 先取り：招待の前に作った足場が在る（権利なし）＝need_clean・tries に need_clean_ashiba
  insert into public.kanri_shiken_ashiba_t values (u5);
  perform pg_temp.jw(u5, m5, 'otp', 0, s5);
  r := public.app_invite_claim(tok2, 'pw-' || left(u5::text,4));
  if r->>'reason' = 'need_clean' and exists (select 1 from exally.app_invite_tries where app = 'kanri_shiken' and uid = u5 and reason = 'need_clean_ashiba' and ashiba_ok_at is null)
     and not exists (select 1 from public.exally_entitlements where account_id = u5 and app = 'kanri_shiken')
  then ok := ok + 1; log := log || ' ✓⑰'; else ng := ng + 1; log := log || ' ✗⑰' || pg_temp.q(r); end if;

  -- ⑱ ★v8 止め1★ tries の在る人を直に free にしても無料にならない → ashiba_ok（管理者だけ）→ claim し直し → 無料・tries が消える
  insert into public.exally_entitlements (account_id, app, plan) values (u5, 'kanri_shiken', 'free');
  perform pg_temp.jw(u5, m5, 'password', 0, s5);
  b := not public.app_is_free('kanri_shiken');
  begin perform public.app_invite_ashiba_ok('kanri_shiken', u5); b := false; exception when insufficient_privilege then null; end;
  perform pg_temp.jw(v_admin, v_admin_mail, 'password', 0, null);
  b := b and public.app_invite_ashiba_ok('kanri_shiken', u5) and not public.app_invite_ashiba_ok('kanri_shiken', u6);
  b := b and exists (select 1 from public.app_invite_tries_list() l where l.uid = u5 and l.ashiba_ok_at is not null and l.email = m5);
  perform pg_temp.jw(u5, m5, 'otp', 0, s5);
  r := public.app_invite_claim(tok2, 'pw-' || left(u5::text,4));
  perform pg_temp.jw(u5, m5, 'password', 0, s5);
  if b and r->>'plan' = 'free' and not exists (select 1 from exally.app_invite_tries where uid = u5) and public.app_is_free('kanri_shiken')
     and exists (select 1 from exally.app_invite_uses where uid = u5 and app = 'kanri_shiken')
  then ok := ok + 1; log := log || ' ✓⑱'; else ng := ng + 1; log := log || ' ✗⑱' || pg_temp.q(r); end if;

  -- ⑲ ★v8 止め2★ 足場の関数が落ちる app＝not_ready・tries に not_ready_ashiba・直に free にしても false
  perform pg_temp.jw(v_admin, v_admin_mail, 'password', 0, null);
  tok3 := (public.app_invite_create('kanri_shiken3'))->>'token';
  perform pg_temp.jw(u6, m6, 'otp', 0, s6);
  r := public.app_invite_claim(tok3, 'pw-' || left(u6::text,4));
  b := r->>'reason' = 'not_ready' and exists (select 1 from exally.app_invite_tries where app = 'kanri_shiken3' and uid = u6 and reason = 'not_ready_ashiba');
  insert into public.exally_entitlements (account_id, app, plan) values (u6, 'kanri_shiken3', 'free');
  perform pg_temp.jw(u6, m6, 'password', 0, s6);
  b := b and not public.app_is_free('kanri_shiken3');
  -- 3b の素通り：tries の在る free は already free で返らず、また 8 で not_ready
  perform pg_temp.jw(u6, m6, 'otp', 0, s6);
  b := b and (public.app_invite_claim(tok3, 'pw-' || left(u6::text,4)))->>'reason' = 'not_ready';
  if b then ok := ok + 1; log := log || ' ✓⑲'; else ng := ng + 1; log := log || ' ✗⑲' || pg_temp.q(r); end if;

  -- ⑳ 3a の not_ready：作った後に足場の関数が消えた app は claim が not_ready・tries も権利も書かない・create も断る
  perform pg_temp.jw(v_admin, v_admin_mail, 'password', 0, null);
  tok := (public.app_invite_create('kanri_shiken3'))->>'token';
  execute 'drop function public.kanri_shiken_boom(uuid)';
  b := not public.app_invite_app_ok('kanri_shiken3');
  begin perform public.app_invite_create('kanri_shiken3'); b := false; exception when others then b := b and sqlerrm = 'not_ready'; end;
  perform pg_temp.jw(u2, m2, 'otp', 0, s2);
  r := public.app_invite_claim(tok, 'pw-' || left(u2::text,4));
  if b and r->>'reason' = 'not_ready' and not exists (select 1 from exally.app_invite_tries where uid = u2)
     and not exists (select 1 from public.exally_entitlements where account_id = u2 and app = 'kanri_shiken3')
  then ok := ok + 1; log := log || ' ✓⑳'; else ng := ng + 1; log := log || ' ✗⑳' || pg_temp.q(r); end if;

  -- ㉑ お試し（期限切れ）→ free・期限なし
  perform pg_temp.jw(v_admin, v_admin_mail, 'password', 0, null);
  tok := (public.app_invite_create('kanri_shiken'))->>'token';
  delete from public.kanri_shiken_ashiba_t where owner = u3;
  update public.exally_entitlements set plan = 'trial', expires_at = now() - interval '1 day' where account_id = u3 and app = 'kanri_shiken';
  perform pg_temp.jw(u3, m3, 'otp', 0, s3);
  r := public.app_invite_claim(tok, 'pw-' || left(u3::text,4));
  if r->>'plan' = 'free' and exists (select 1 from public.exally_entitlements where account_id = u3 and app = 'kanri_shiken' and plan = 'free' and expires_at is null)
  then ok := ok + 1; log := log || ' ✓㉑'; else ng := ng + 1; log := log || ' ✗㉑' || pg_temp.q(r); end if;

  -- ㉒ v10：期限は入れられない（作った時も null）・取り消しの字は revoked・取り消しは1回だけ
  perform pg_temp.jw(v_admin, v_admin_mail, 'password', 0, null);
  t := public.app_invite_create('kanri_shiken'); tok := t->>'token';
  b := (t->'expires_at') = 'null'::jsonb;
  begin update exally.app_invites set expires_at = now() + interval '1 day' where id = (t->>'id')::uuid; b := false; exception when check_violation then null; end;
  t := public.app_invite_create('kanri_shiken'); tok2 := t->>'token';
  b := b and public.app_invite_revoke((t->>'id')::uuid) and not public.app_invite_revoke((t->>'id')::uuid);
  perform pg_temp.jw(u2, m2, 'otp', 0, s2);
  if b and (public.app_invite_claim(tok2, 'x'))->>'reason' = 'revoked' then ok := ok + 1; log := log || ' ✓㉒'; else ng := ng + 1; log := log || ' ✗㉒'; end if;

  -- ㉓ ★v8 止め3★ 古い claim(text)・app_uid_trusted・app_trusted_since は無い
  if to_regprocedure('public.app_invite_claim(text)') is null and to_regprocedure('public.app_uid_trusted(text)') is null
     and to_regprocedure('public.app_trusted_since(text)') is null and to_regprocedure('public.app_invite_claim(text,text)') is not null
  then ok := ok + 1; log := log || ' ✓㉓'; else ng := ng + 1; log := log || ' ✗㉓'; end if;

  -- ㉔ anon は呼べない・authenticated は呼べる（proacl を読む）
  b := true;
  foreach e in array array['public.app_invite_claim(text,text)','public.app_is_free(text)','public.app_sess_alive()','public.app_invite_ashiba_ok(text,uuid)',
                           'public.app_invite_tries_list()','public.app_invite_app_set(text,regprocedure,text)','public.app_invite_app_ok(text)','public.app_invite_create(text)'] loop
    b := b and not has_function_privilege('anon', e, 'execute') and has_function_privilege('authenticated', e, 'execute');
  end loop;
  if b then ok := ok + 1; log := log || ' ✓㉔'; else ng := ng + 1; log := log || ' ✗㉔'; end if;

  -- ㉕ 管理者でない人は tries の一覧を読めない・一覧の関数も弾く
  perform pg_temp.jw(u2, m2, 'otp', 0, s2);
  b := true;
  begin perform * from public.app_invite_tries_list(); b := false; exception when insufficient_privilege then null; end;
  begin perform * from public.app_admin_list(); b := false; exception when insufficient_privilege then null; end;
  if b then ok := ok + 1; log := log || ' ✓㉕'; else ng := ng + 1; log := log || ' ✗㉕'; end if;

  -- ㉖ 本物の役（authenticated）：新しい表は 0行に見えて書けない・anon は claim を呼べない・claim は実行の権利だけで通る
  perform pg_temp.jw(v_admin, v_admin_mail, 'password', 0, null);
  tok := (public.app_invite_create('kanri_shiken'))->>'token';
  perform pg_temp.jw(u2, m2, 'otp', 0, s2);
  delete from public.exally_entitlements where account_id = u2 and app = 'kanri_shiken';
  b := true;
  execute 'set local role anon';
  begin perform public.app_invite_claim(tok, 'x'); b := false; exception when insufficient_privilege then null; end;
  execute 'set local role authenticated';
  select count(*) into n from exally.app_invite_tries; b := b and n = 0;
  select count(*) into n from exally.app_invite_apps;  b := b and n = 0;
  begin insert into exally.app_invite_tries (app, uid, reason) values ('kanri_shiken', u2, 'x'); b := false; exception when insufficient_privilege then null; end;
  begin insert into exally.app_invite_apps (app, ashiba_fn, checked) values ('kanri_shiken9', 'public.kanri_shiken_ashiba(uuid)'::regprocedure, 'x'); b := false; exception when insufficient_privilege then null; end;
  r := public.app_invite_claim(tok, 'pw-' || left(u2::text,4));
  b := b and r->>'plan' = 'free' and public.app_is_free('kanri_shiken');
  execute 'reset role';
  if b then ok := ok + 1; log := log || ' ✓㉖'; else ng := ng + 1; log := log || ' ✗㉖' || pg_temp.q(r); end if;

  -- ㉗ 招待を使っていない今の free 行は パスワードでも free（今まで通り）・その人に tries が在れば false
  insert into public.exally_entitlements (account_id, app, plan) values (u6, 'kanri_shiken', 'free');
  perform pg_temp.jw(u6, m6, 'password', 0, s6);
  b := public.app_is_free('kanri_shiken');
  insert into exally.app_invite_tries (app, uid, reason) values ('kanri_shiken', u6, 'need_clean_ashiba');
  b := b and not public.app_is_free('kanri_shiken');
  if b then ok := ok + 1; log := log || ' ✓㉗'; else ng := ng + 1; log := log || ' ✗㉗'; end if;

  -- ㉘ mfa・メール以外の入口も need_clean（tries に訳）
  delete from exally.app_invite_tries where uid = u6 and app = 'kanri_shiken';
  delete from public.exally_entitlements where account_id = u6 and app = 'kanri_shiken';
  perform pg_temp.jw(v_admin, v_admin_mail, 'password', 0, null);
  tok := (public.app_invite_create('kanri_shiken'))->>'token';
  insert into auth.mfa_factors (id, user_id, friendly_name, factor_type, status, created_at, updated_at) values (gen_random_uuid(), u6, 'k', 'totp', 'verified', now(), now());
  perform pg_temp.jw(u6, m6, 'otp', 0, s6);
  -- claim と exists を1つの文にしない（同じ文の中では claim が書いた行が見えない）
  r := public.app_invite_claim(tok, 'pw-' || left(u6::text,4));
  b := r->>'reason' = 'need_clean' and exists (select 1 from exally.app_invite_tries where uid = u6 and app = 'kanri_shiken' and reason = 'need_clean_mfa');
  delete from auth.mfa_factors where user_id = u6;
  insert into auth.identities (id, provider_id, user_id, identity_data, provider, created_at, updated_at) values (gen_random_uuid(), 'g-' || u6, u6, '{}'::jsonb, 'google', now(), now());
  r := public.app_invite_claim(tok, 'pw-' || left(u6::text,4));
  b := b and r->>'reason' = 'need_clean' and exists (select 1 from exally.app_invite_tries where uid = u6 and app = 'kanri_shiken' and reason = 'need_clean_identity');
  if b then ok := ok + 1; log := log || ' ✓㉘'; else ng := ng + 1; log := log || ' ✗㉘'; end if;

  -- ㉙ app_sess_alive：生きた本人のセッションだけ true
  perform pg_temp.jw(u6, m6, 'password', 0, s6);              b := public.app_sess_alive();
  perform pg_temp.jw(u6, m6, 'password', 0, s5);              b := b and not public.app_sess_alive();
  perform pg_temp.jw(u6, m6, 'password', 0, gen_random_uuid()); b := b and not public.app_sess_alive();
  perform set_config('request.jwt.claims', '{"role":"anon"}', true); b := b and not public.app_sess_alive();
  if b then ok := ok + 1; log := log || ' ✓㉙'; else ng := ng + 1; log := log || ' ✗㉙'; end if;

  -- ㉚ 招待の一覧・tries の一覧（管理者）は動く
  perform pg_temp.jw(v_admin, v_admin_mail, 'password', 0, null);
  select count(*) into n from public.app_invite_tries_list() l where l.app = 'kanri_shiken3' and l.uid = u6 and l.reason = 'not_ready_ashiba';
  if n = 1 and exists (select 1 from public.app_invite_list() l where l.app = 'kanri_shiken' and l.used_email = lower(m1)) then ok := ok + 1; log := log || ' ✓㉚'; else ng := ng + 1; log := log || ' ✗㉚ n=' || n; end if;

  -- 試しの app 4（足場の関数は kanri_shiken_ashiba・u1 u2 u6 は足場0）・u6 の google を外す
  delete from auth.identities where user_id = u6 and provider <> 'email';
  b := public.app_invite_app_set('kanri_shiken4', 'public.kanri_shiken_ashiba(uuid)'::regprocedure, 'test: v10');

  -- ㊱ create の返しの token と倉庫の url_token が同じ・links に出る・期限 null
  t := public.app_invite_create('kanri_shiken4'); tok4 := t->>'token'; v_inv4 := (t->>'id')::uuid;
  if b and exists (select 1 from exally.app_invites where id = v_inv4 and url_token = tok4 and expires_at is null)
     and exists (select 1 from public.app_invite_links() l where l.id = v_inv4 and l.url_token = tok4)
  then ok := ok + 1; log := log || ' ✓㊱'; else ng := ng + 1; log := log || ' ✗㊱'; end if;

  -- ㉛ 2人が同じURLで無料・uses 2行・パスワードで入り直しても無料
  perform pg_temp.jw(u1, m1, 'otp', 0, s1); r := public.app_invite_claim(tok4, 'pw-' || left(u1::text,4));
  b := r->>'plan' = 'free';
  perform pg_temp.jw(u2, m2, 'otp', 0, s2); r := public.app_invite_claim(tok4, 'pw-' || left(u2::text,4));
  b := b and r->>'plan' = 'free';
  perform pg_temp.jw(u1, m1, 'password', 0, s1); b := b and public.app_is_free('kanri_shiken4');
  perform pg_temp.jw(u2, m2, 'password', 0, s2); b := b and public.app_is_free('kanri_shiken4');
  if b and pg_temp.nu(tok4) = 2 then ok := ok + 1; log := log || ' ✓㉛'; else ng := ng + 1; log := log || ' ✗㉛' || pg_temp.q(r); end if;

  -- ㉝ 同じ人がもう一度＝already free・uses は2行のまま
  perform pg_temp.jw(u1, m1, 'otp', 0, s1); r := public.app_invite_claim(tok4, 'pw-' || left(u1::text,4));
  if r->>'already' = 'free' and pg_temp.nu(tok4) = 2 then ok := ok + 1; log := log || ' ✓㉝'; else ng := ng + 1; log := log || ' ✗㉝' || pg_temp.q(r); end if;

  -- ㉜ 取り消し＝url_token が消え links に出ない・3人目は revoked で権利なし・前の2人は無料のまま・一覧に2人
  perform pg_temp.jw(v_admin, v_admin_mail, 'password', 0, null);
  b := public.app_invite_revoke(v_inv4);
  b := b and exists (select 1 from exally.app_invites where id = v_inv4 and url_token is null and revoked_at is not null)
         and not exists (select 1 from public.app_invite_links() l where l.id = v_inv4);
  select count(*) into n from public.app_invite_uses_list() l where l.invite_id = v_inv4 and l.email in (lower(m1), lower(m2));
  b := b and n = 2;
  perform pg_temp.jw(u6, m6, 'otp', 0, s6); r := public.app_invite_claim(tok4, 'pw-' || left(u6::text,4));
  b := b and r->>'reason' = 'revoked' and not exists (select 1 from public.exally_entitlements where account_id = u6 and app = 'kanri_shiken4');
  perform pg_temp.jw(u1, m1, 'password', 0, s1); b := b and public.app_is_free('kanri_shiken4');
  perform pg_temp.jw(u2, m2, 'password', 0, s2); b := b and public.app_is_free('kanri_shiken4');
  -- 使った時のアドレスと違う jwt は false（002 と同じ）
  perform pg_temp.jw(u2, 'other-' || m2, 'otp', 0, s2); b := b and not public.app_is_free('kanri_shiken4');
  if b then ok := ok + 1; log := log || ' ✓㉜'; else ng := ng + 1; log := log || ' ✗㉜' || pg_temp.q(r); end if;

  -- ㉟ 新しい関数・作り直した関数を anon は呼べない・authenticated は呼べる・管理者でない人は links／uses_list で弾かれる・uses は直に書けない
  b := true;
  foreach e in array array['public.app_invite_links()','public.app_invite_uses_list()','public.app_invite_revoke(uuid)','public.app_invite_list()','public.app_admin_list()'] loop
    b := b and not has_function_privilege('anon', e, 'execute') and has_function_privilege('authenticated', e, 'execute');
  end loop;
  perform pg_temp.jw(u2, m2, 'otp', 0, s2);
  begin perform * from public.app_invite_links(); b := false; exception when insufficient_privilege then null; end;
  begin perform * from public.app_invite_uses_list(); b := false; exception when insufficient_privilege then null; end;
  execute 'set local role authenticated';
  select count(*) into n from exally.app_invite_uses; b := b and n = 0;
  begin insert into exally.app_invite_uses (invite_id, app, uid, email) values (v_inv4, 'kanri_shiken4', u2, 'x'); b := false; exception when insufficient_privilege then null; end;
  execute 'reset role';
  -- 招待の行は uses が在ると消せない（restrict）
  begin delete from exally.app_invites where id = v_inv4; b := false; exception when foreign_key_violation then null; end;
  if b then ok := ok + 1; log := log || ' ✓㉟'; else ng := ng + 1; log := log || ' ✗㉟'; end if;

  -- ㊲ 003 の頭の止め（supabase/003 と同じ字・tests/shotai-v10.test.mjs が突き合わせる）：使い済みの行が在れば raise
  b := true;
  begin
    execute $e$
do $h$
begin
  if exists (select 1 from exally.app_invites where used_at is not null or expires_at <= now()) then
    raise exception '003: 使い済みか期限切れの招待が在る＝当てない（取り消すか消してから）';
  end if;
end $h$
$e$;
  exception when others then b := false; end;
  update exally.app_invites set used_at = now() where id = v_inv4;
  begin
    execute $e$
do $h$
begin
  if exists (select 1 from exally.app_invites where used_at is not null or expires_at <= now()) then
    raise exception '003: 使い済みか期限切れの招待が在る＝当てない（取り消すか消してから）';
  end if;
end $h$
$e$;
    b := false;
  exception when others then b := b and sqlerrm like '003:%'; end;
  update exally.app_invites set used_at = null where id = v_inv4;
  if b then ok := ok + 1; log := log || ' ✓㊲'; else ng := ng + 1; log := log || ' ✗㊲'; end if;

  -- ㊳ 表の列に pg_upgrade が止まる reg 系の型が無い（本番前 taiketsu 止め1）・足場は「スキーマ.名前(引数)」の字で残り app_invite_app_ok が引ける
  if not exists (select 1 from pg_attribute at join pg_class c on c.oid = at.attrelid join pg_namespace n on n.oid = c.relnamespace
                  where n.nspname in ('exally', 'public') and c.relkind in ('r', 'p', 'm') and at.attnum > 0 and not at.attisdropped
                    and at.atttypid in ('regproc'::regtype, 'regprocedure'::regtype, 'regoper'::regtype, 'regoperator'::regtype,
                                        'regconfig'::regtype, 'regdictionary'::regtype, 'regnamespace'::regtype, 'regcollation'::regtype))
     and (select a.ashiba_fn::text from exally.app_invite_apps a where a.app = 'kanri_shiken') = 'public.kanri_shiken_ashiba(uuid)'
     and public.app_invite_app_ok('kanri_shiken')
  then ok := ok + 1; log := log || ' ✓㊳'; else ng := ng + 1; log := log || ' ✗㊳'; end if;

  raise exception 'KEKKA ok=% ng=% :%', ok, ng, log;
end $$;
