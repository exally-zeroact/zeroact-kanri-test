-- 002_invite_v8.sql — 招待の無料 v8（docs/shotai-v8.md）。001 の上に当てる（001 は本番 tnfw に当て済み＝書き換えない）。
-- 変わる所：
--   claim は claim(p_token, p_password) だけ（古い claim(text) は消す＝1引数の呼びが確かめを抜けない）
--   無料は claim の時に確かめて記録した事で決める＝後でパスワードで入っても消えない（amr は読む式で見ない）
--   消えたセッションの JWT（1時間残る）は app_sess_alive() で false
--   招待を作れるのは app_invite_apps に ready で在る app だけ（足場を数える関数つき）
--   足場・mfa・確かめ待ちの変更などで止めた (app, uid) は app_invite_tries に残る＝直に free にしても無料にならない

alter table exally.app_invites add column if not exists claim_session uuid;

-- 招待を使う app の登録（管理者だけが書く・読む）
create table if not exists exally.app_invite_apps (
  app        text primary key check (app ~ '^[a-z][a-z0-9_]{1,30}$'),
  ashiba_fn  text not null,  -- 「スキーマ.名前(引数の型)」の字（reg 系の型を表に置くと pg_upgrade が止まる＝本番前 taiketsu 止め1）
  ready_at   timestamptz not null default now(),
  checked    text not null,
  set_by     uuid references auth.users(id) on delete set null
);
-- 前の 002 で regprocedure の列で作った倉庫（khaw）は字に変える（スキーマ付きの字にするため search_path を pg_catalog だけにして写す）
do $c$
begin
  if exists (select 1 from pg_attribute where attrelid = 'exally.app_invite_apps'::regclass and attname = 'ashiba_fn'
               and atttypid = 'regprocedure'::regtype) then
    set local search_path = pg_catalog;
    alter table exally.app_invite_apps alter column ashiba_fn type text using ashiba_fn::text;
  end if;
end $c$;
alter table exally.app_invite_apps enable row level security;
drop policy if exists aia_admin_read on exally.app_invite_apps;
create policy aia_admin_read on exally.app_invite_apps for select using (public.is_exally_admin());
revoke all on exally.app_invite_apps from anon, authenticated, public;
grant select on exally.app_invite_apps to authenticated;

-- claim が止めた (app, uid) の印（claim と app_invite_ashiba_ok だけが書く）
create table if not exists exally.app_invite_tries (
  app           text not null check (app ~ '^[a-z][a-z0-9_]{1,30}$'),
  uid           uuid not null references auth.users(id) on delete cascade,
  reason        text not null,
  at            timestamptz not null default now(),
  ashiba_ok_at  timestamptz,
  ashiba_ok_by  uuid references auth.users(id) on delete set null,
  primary key (app, uid)
);
alter table exally.app_invite_tries enable row level security;
drop policy if exists ait_admin_read on exally.app_invite_tries;
create policy ait_admin_read on exally.app_invite_tries for select using (public.is_exally_admin());
revoke all on exally.app_invite_tries from anon, authenticated, public;
grant select on exally.app_invite_tries to authenticated;

-- その app の足場の関数が今も在り、形（引数 uuid・返し int）が合うか
create or replace function public.app_invite_app_ok(p_app text)
returns boolean language sql stable security definer set search_path = pg_catalog, public as $$
  select exists (
    select 1 from exally.app_invite_apps a join pg_proc p on p.oid = to_regprocedure(a.ashiba_fn)::oid
     where a.app = p_app and a.ready_at is not null
       and p.pronargs = 1 and p.proargtypes[0] = 'uuid'::regtype and p.prorettype = 'int4'::regtype
  );
$$;

-- 登録（管理者だけ・その app の席の①〜③の済みの知らせの場所を checked に書く）
create or replace function public.app_invite_app_set(p_app text, p_fn regprocedure, p_checked text)
returns boolean language plpgsql volatile security definer set search_path = pg_catalog, public as $$
begin
  if not public.is_exally_admin() then raise exception 'not admin' using errcode = '42501'; end if;
  if coalesce(btrim(p_checked), '') = '' then raise exception 'checked が空' using errcode = '22023'; end if;
  if not exists (select 1 from pg_proc p where p.oid = p_fn::oid and p.pronargs = 1
                   and p.proargtypes[0] = 'uuid'::regtype and p.prorettype = 'int4'::regtype) then
    raise exception '足場の関数の形が違う（引数 uuid・返し int）' using errcode = '22023';
  end if;
  insert into exally.app_invite_apps (app, ashiba_fn, ready_at, checked, set_by)
    values (p_app, (select format('%I.%I(%s)', n.nspname, p.proname, oidvectortypes(p.proargtypes))
                      from pg_proc p join pg_namespace n on n.oid = p.pronamespace where p.oid = p_fn::oid),
            now(), p_checked, auth.uid())
    on conflict (app) do update set ashiba_fn = excluded.ashiba_fn, ready_at = now(), checked = excluded.checked, set_by = excluded.set_by;
  return true;
end $$;

-- 招待を作る：ready で無い app は断る（not_ready）
create or replace function public.app_invite_create(p_app text)
returns jsonb language plpgsql volatile security definer set search_path = pg_catalog, public as $$
declare v_raw text; v_id uuid; v_exp timestamptz;
begin
  if not public.is_exally_admin() then raise exception 'not admin' using errcode = '42501'; end if;
  if not public.app_invite_app_ok(p_app) then raise exception 'not_ready' using errcode = 'P0001'; end if;
  v_raw := encode(extensions.gen_random_bytes(32), 'hex');
  insert into exally.app_invites (app, token_hash, created_by)
    values (p_app, encode(sha256(convert_to(v_raw, 'UTF8')), 'hex'), auth.uid())
    returning id, expires_at into v_id, v_exp;
  return jsonb_build_object('id', v_id, 'token', v_raw, 'expires_at', v_exp);
end $$;

-- 今のセッション（jwt の session_id）が auth.sessions に生きているか
create or replace function public.app_sess_alive()
returns boolean language sql stable security definer set search_path = pg_catalog, public as $$
  select coalesce(auth.uid() is not null and exists (
    select 1 from auth.sessions s
     where s.id = nullif(auth.jwt()->>'session_id', '')::uuid and s.user_id = auth.uid()
       and (s.not_after is null or s.not_after > now())
  ), false);
$$;

drop function if exists public.app_invite_claim(text);

-- 招待を受ける（本人のセッションで呼ぶ・例外を投げない）。順は docs/shotai-v8.md の 1〜10。
create or replace function public.app_invite_claim(p_token text, p_password text)
returns jsonb language plpgsql volatile security definer set search_path = pg_catalog, public as $$
declare v_uid uuid := auth.uid(); v_sid uuid; v_u auth.users%rowtype;
        v_hash text; v_inv exally.app_invites%rowtype; v_plan text; v_exp timestamptz; v_has_ent boolean;
        v_try exally.app_invite_tries%rowtype; v_fn regprocedure; v_call text; v_n int; v_reason text; v_age numeric;
begin
  -- 1 メールのリンクで1時間以内に入った本人
  if v_uid is null then return jsonb_build_object('ok', false, 'reason', 'need_otp'); end if;
  select * into v_u from auth.users u where u.id = v_uid;
  if v_u.email is null or coalesce(v_u.is_anonymous, false) or nullif(v_u.phone, '') is not null
     or not public.app_session_by_mail(3600)
     or lower(coalesce(auth.jwt()->>'email', '')) <> lower(v_u.email) then
    return jsonb_build_object('ok', false, 'reason', 'need_otp');
  end if;
  -- 2 今のセッションが生きている
  if not public.app_sess_alive() then return jsonb_build_object('ok', false, 'reason', 'need_otp'); end if;
  v_sid := (auth.jwt()->>'session_id')::uuid;

  -- 3a 招待の字（crypt より先）・その app が ready
  if p_token is null or p_token !~ '^[0-9a-f]{64}$' then return jsonb_build_object('ok', false, 'reason', 'bad'); end if;
  v_hash := encode(sha256(convert_to(p_token, 'UTF8')), 'hex');
  select * into v_inv from exally.app_invites where token_hash = v_hash for update;
  if not found then return jsonb_build_object('ok', false, 'reason', 'bad'); end if;
  if v_inv.revoked_at is not null then return jsonb_build_object('ok', false, 'reason', 'revoked'); end if;
  if v_inv.used_at is not null then return jsonb_build_object('ok', false, 'reason', 'used'); end if;
  if v_inv.expires_at <= now() then return jsonb_build_object('ok', false, 'reason', 'expired'); end if;
  if not public.app_invite_app_ok(v_inv.app) then return jsonb_build_object('ok', false, 'reason', 'not_ready'); end if;

  -- 3b 権利を先に見る（どれも招待は減らさない・何も書かない）
  select e.plan, e.expires_at, true into v_plan, v_exp, v_has_ent
    from public.exally_entitlements e where e.account_id = v_uid and e.app = v_inv.app for update;
  select * into v_try from exally.app_invite_tries t where t.app = v_inv.app and t.uid = v_uid for update;
  if v_plan = 'disabled' then return jsonb_build_object('ok', false, 'reason', 'stopped'); end if;
  if v_plan = 'paid' then return jsonb_build_object('ok', true, 'app', v_inv.app, 'already', 'paid'); end if;
  if v_plan = 'free' and (v_exp is null or v_exp > now()) and v_try.uid is null then
    return jsonb_build_object('ok', true, 'app', v_inv.app, 'already', 'free');
  end if;

  -- 4 パスワードが合う本人（先取りの他人はこの字を知っていても 5〜8 で止まる）
  select * into v_u from auth.users u where u.id = v_uid for update;
  if coalesce(v_u.encrypted_password, '') = '' or p_password is null
     or extensions.crypt(p_password, v_u.encrypted_password) <> v_u.encrypted_password then
    return jsonb_build_object('ok', false, 'reason', 'need_password');
  end if;
  -- 5 パスワード・入り方が動いた直後は待つ（競りの窓 0.2秒の 75倍）
  v_age := extract(epoch from (now() - v_u.updated_at));
  if v_u.updated_at is null or v_age < 15 then
    return jsonb_build_object('ok', false, 'reason', 'wait', 'sec', greatest(1, ceil(15 - coalesce(v_age, 0)))::int);
  end if;
  -- 6 今以外のセッション 0
  if exists (select 1 from auth.sessions s where s.user_id = v_uid and s.id <> v_sid) then
    return jsonb_build_object('ok', false, 'reason', 'need_signout');
  end if;

  -- 7 mfa・メール以外の入口・確かめ待ちの変更が無い
  if exists (select 1 from auth.mfa_factors f where f.user_id = v_uid) then v_reason := 'need_clean_mfa';
  elsif exists (select 1 from auth.identities i where i.user_id = v_uid and i.provider <> 'email') then v_reason := 'need_clean_identity';
  elsif coalesce(v_u.email_change, '') <> '' or coalesce(v_u.phone_change, '') <> ''
     or coalesce(v_u.email_change_token_new, '') <> '' or coalesce(v_u.email_change_token_current, '') <> ''
     or exists (select 1 from auth.one_time_tokens o where o.user_id = v_uid
                 and o.token_type::text in ('email_change_token_new', 'email_change_token_current', 'phone_change_token')) then
    v_reason := 'need_clean_change';
  end if;

  -- 8 足場をいつも数える（ashiba_ok の付いたこの (app, uid) だけ飛ばす）
  if v_reason is null and v_try.ashiba_ok_at is null then
    select to_regprocedure(a.ashiba_fn) into v_fn from exally.app_invite_apps a where a.app = v_inv.app;
    select format('select %I.%I($1)', n.nspname, p.proname) into v_call
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace where p.oid = v_fn::oid;
    begin
      execute v_call into v_n using v_uid;
    exception when others then v_n := null;
    end;
    if v_n is null then v_reason := 'not_ready_ashiba';
    elsif v_n > 0 then v_reason := 'need_clean_ashiba';
    end if;
  end if;

  -- 10 止めた訳を (app, uid) に残す（招待は減らさない・ashiba_ok は消さない）
  if v_reason is not null then
    insert into exally.app_invite_tries (app, uid, reason, at) values (v_inv.app, v_uid, v_reason, now())
      on conflict (app, uid) do update set reason = excluded.reason, at = excluded.at;
    return jsonb_build_object('ok', false,
      'reason', case when v_reason = 'not_ready_ashiba' then 'not_ready' else 'need_clean' end);
  end if;

  -- 9 無料を付ける（無し／trial／期限切れ free／tries の在る free）・招待を記録・tries を消す
  if v_has_ent then
    update public.exally_entitlements set plan = 'free', expires_at = null, email = lower(v_u.email),
           note = 'invite:' || v_inv.id, updated_at = now()
     where account_id = v_uid and app = v_inv.app;
  else
    insert into public.exally_entitlements (account_id, app, plan, email, expires_at, note, created_at, updated_at)
      values (v_uid, v_inv.app, 'free', lower(v_u.email), null, 'invite:' || v_inv.id, now(), now());
  end if;
  update exally.app_invites set used_by = v_uid, used_email = lower(v_u.email), used_at = now(), claim_session = v_sid
   where id = v_inv.id;
  delete from exally.app_invite_tries where app = v_inv.app and uid = v_uid;
  return jsonb_build_object('ok', true, 'app', v_inv.app, 'plan', 'free');
exception when others then
  return jsonb_build_object('ok', false, 'reason', 'error');
end $$;

-- 読む式：free（期限なしか先）かつ tries が無い かつ（招待を使っていない or 招待のアドレスのまま・電話なし・匿名でない・セッションが生きている）
create or replace function public.app_is_free(p_app text)
returns boolean language sql stable security definer set search_path = pg_catalog, public as $$
  select coalesce(exists (
    select 1 from public.exally_entitlements e
     where e.account_id = auth.uid() and e.app = p_app and e.plan = 'free'
       and (e.expires_at is null or e.expires_at > now())
       and not exists (select 1 from exally.app_invite_tries t where t.app = e.app and t.uid = e.account_id)
       and (
         not exists (select 1 from exally.app_invites i where i.used_by = e.account_id and i.app = e.app)
         or (public.app_sess_alive()
             and exists (select 1 from auth.users u where u.id = e.account_id
                          and nullif(u.phone, '') is null and not coalesce(u.is_anonymous, false))
             and not exists (select 1 from exally.app_invites i
                              where i.used_by = e.account_id and i.app = e.app
                                and i.used_email is distinct from lower(coalesce(auth.jwt()->>'email', ''))))
       )
  ), false);
$$;

drop function if exists public.app_uid_trusted(text);
drop function if exists public.app_trusted_since(text);

-- 管理の道：司さんが本人の物と確かめた (app, uid) の 8 だけを飛ばす
create or replace function public.app_invite_ashiba_ok(p_app text, p_uid uuid)
returns boolean language plpgsql volatile security definer set search_path = pg_catalog, public as $$
declare n int;
begin
  if not public.is_exally_admin() then raise exception 'not admin' using errcode = '42501'; end if;
  update exally.app_invite_tries set ashiba_ok_at = now(), ashiba_ok_by = auth.uid() where app = p_app and uid = p_uid;
  get diagnostics n = row_count; return n = 1;
end $$;

-- 管理画面の「招待の確かめ待ち」
create or replace function public.app_invite_tries_list()
returns table (app text, uid uuid, email text, reason text, at timestamptz, ashiba_ok_at timestamptz)
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  if not public.is_exally_admin() then raise exception 'not admin' using errcode = '42501'; end if;
  return query select t.app, t.uid, u.email::text, t.reason, t.at, t.ashiba_ok_at
    from exally.app_invite_tries t join auth.users u on u.id = t.uid order by t.at desc;
end $$;

revoke all on function public.app_invite_app_ok(text) from public, anon;
revoke all on function public.app_invite_app_set(text, regprocedure, text) from public, anon;
revoke all on function public.app_invite_create(text) from public, anon;
revoke all on function public.app_sess_alive() from public, anon;
revoke all on function public.app_invite_claim(text, text) from public, anon;
revoke all on function public.app_is_free(text) from public, anon;
revoke all on function public.app_invite_ashiba_ok(text, uuid) from public, anon;
revoke all on function public.app_invite_tries_list() from public, anon;
grant execute on function public.app_invite_app_ok(text) to authenticated;
grant execute on function public.app_invite_app_set(text, regprocedure, text) to authenticated;
grant execute on function public.app_invite_create(text) to authenticated;
grant execute on function public.app_sess_alive() to authenticated;
grant execute on function public.app_invite_claim(text, text) to authenticated;
grant execute on function public.app_is_free(text) to authenticated;
grant execute on function public.app_invite_ashiba_ok(text, uuid) to authenticated;
grant execute on function public.app_invite_tries_list() to authenticated;
