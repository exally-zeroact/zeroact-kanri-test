-- 003_invite_multi.sql — 招待URL 1本を何人でも・期限なし（docs/shotai-v10.md）。002 の後に当てる（001・002 は書き換えない）。
-- 003 で変わった所（001 の頭の説明の「7日・1回だけ・倉庫には sha256 だけ・used／expired」は 003 から違う）：
--   期限なし（expires_at はいつも null）・1本の字を何人でも使える（使った人は app_invite_uses に1行ずつ）
--   生の字（url_token）を管理者だけが読める所に置く＝取り消していないURLは後からもう一度出せる・取り消すと消す
--   取り消しは新しく入るのを止めるだけ＝入った人は無料のまま
--   claim の返しから used・expired は無くなる（revoked・bad 等は今のまま）

-- 0 頭の止め：使い済み・期限切れの招待が在れば当てない（1人宛ての字を何人でも・ずっと無料に生き返らせない）
do $h$
begin
  if exists (select 1 from exally.app_invites where used_at is not null or expires_at <= now()) then
    raise exception '003: 使い済みか期限切れの招待が在る＝当てない（取り消すか消してから）';
  end if;
end $h$;

-- 1 期限なし
alter table exally.app_invites alter column expires_at drop default;
alter table exally.app_invites alter column expires_at drop not null;
update exally.app_invites set expires_at = null where expires_at is not null;
alter table exally.app_invites drop constraint if exists app_invites_no_expiry;
alter table exally.app_invites add constraint app_invites_no_expiry check (expires_at is null);

-- 2 使った人（招待1本に何人でも・同じ人は1行）
create table if not exists exally.app_invite_uses (
  invite_id     uuid not null references exally.app_invites(id) on delete restrict,
  app           text not null check (app ~ '^[a-z][a-z0-9_]{1,30}$'),
  uid           uuid not null references auth.users(id) on delete cascade,
  email         text not null,
  at            timestamptz not null default now(),
  claim_session uuid,
  primary key (invite_id, uid)
);
create index if not exists app_invite_uses_uid_app on exally.app_invite_uses (uid, app);
alter table exally.app_invite_uses enable row level security;
drop policy if exists aiu_admin_read on exally.app_invite_uses;
create policy aiu_admin_read on exally.app_invite_uses for select using (public.is_exally_admin());
revoke all on exally.app_invite_uses from anon, authenticated, public;
grant select on exally.app_invite_uses to authenticated;
insert into exally.app_invite_uses (invite_id, app, uid, email, at, claim_session)
  select i.id, i.app, i.used_by, coalesce(i.used_email, ''), coalesce(i.used_at, now()), i.claim_session
    from exally.app_invites i where i.used_by is not null
  on conflict do nothing;

-- 3 生の字（新しく作る物だけ・取り消すと null）
alter table exally.app_invites add column if not exists url_token text check (url_token is null or url_token ~ '^[0-9a-f]{64}$');

create or replace function public.app_invite_create(p_app text)
returns jsonb language plpgsql volatile security definer set search_path = pg_catalog, public as $$
declare v_raw text; v_id uuid; v_exp timestamptz;
begin
  if not public.is_exally_admin() then raise exception 'not admin' using errcode = '42501'; end if;
  if not public.app_invite_app_ok(p_app) then raise exception 'not_ready' using errcode = 'P0001'; end if;
  v_raw := encode(extensions.gen_random_bytes(32), 'hex');
  insert into exally.app_invites (app, token_hash, created_by, url_token)
    values (p_app, encode(sha256(convert_to(v_raw, 'UTF8')), 'hex'), auth.uid(), v_raw)
    returning id, expires_at into v_id, v_exp;
  return jsonb_build_object('id', v_id, 'token', v_raw, 'expires_at', v_exp);
end $$;

-- 管理者だけ・取り消していない招待の id と生の字（003 の前に作った物は url_token が null）
create or replace function public.app_invite_links()
returns table (id uuid, url_token text)
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  if not public.is_exally_admin() then raise exception 'not admin' using errcode = '42501'; end if;
  return query select i.id, i.url_token from exally.app_invites i where i.revoked_at is null order by i.created_at desc;
end $$;

-- 4 招待を受ける（002 の本文から ①used ②expired を外し、招待への記録を app_invite_uses へ・他は 002 のまま）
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
  insert into exally.app_invite_uses (invite_id, app, uid, email, at, claim_session)
    values (v_inv.id, v_inv.app, v_uid, lower(v_u.email), now(), v_sid)
    on conflict (invite_id, uid) do update set email = excluded.email, at = excluded.at, claim_session = excluded.claim_session;
  delete from exally.app_invite_tries where app = v_inv.app and uid = v_uid;
  return jsonb_build_object('ok', true, 'app', v_inv.app, 'plan', 'free');
exception when others then
  return jsonb_build_object('ok', false, 'reason', 'error');
end $$;

-- 5 読む式：「招待を使った」を app_invite_uses から（意味は 002 と同じ・取り消しは見ない＝入った人は無料のまま）
create or replace function public.app_is_free(p_app text)
returns boolean language sql stable security definer set search_path = pg_catalog, public as $$
  select coalesce(exists (
    select 1 from public.exally_entitlements e
     where e.account_id = auth.uid() and e.app = p_app and e.plan = 'free'
       and (e.expires_at is null or e.expires_at > now())
       and not exists (select 1 from exally.app_invite_tries t where t.app = e.app and t.uid = e.account_id)
       and (
         not exists (select 1 from exally.app_invite_uses x where x.uid = e.account_id and x.app = e.app)
         or (public.app_sess_alive()
             and exists (select 1 from auth.users u where u.id = e.account_id
                          and nullif(u.phone, '') is null and not coalesce(u.is_anonymous, false))
             and not exists (select 1 from exally.app_invite_uses x
                              where x.uid = e.account_id and x.app = e.app
                                and x.email is distinct from lower(coalesce(auth.jwt()->>'email', ''))))
       )
  ), false);
$$;

-- 6 取り消し＝取り消していない物は全部取り消せる・生の字を消す
create or replace function public.app_invite_revoke(p_id uuid)
returns boolean language plpgsql volatile security definer set search_path = pg_catalog, public as $$
declare n int;
begin
  if not public.is_exally_admin() then raise exception 'not admin' using errcode = '42501'; end if;
  update exally.app_invites set revoked_at = now(), url_token = null where id = p_id and revoked_at is null;
  get diagnostics n = row_count; return n = 1;
end $$;

-- 7 人の一覧の「招待」の印を app_invite_uses から（返しの形は同じ）
create or replace function public.app_admin_list()
returns table (account_id uuid, app text, plan text, email text, expires_at timestamptz,
               created_at timestamptz, updated_at timestamptz, invited boolean, is_anonymous boolean)
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  if not public.is_exally_admin() then raise exception 'not admin' using errcode = '42501'; end if;
  return query
    select e.account_id, e.app, e.plan, u.email::text, e.expires_at, e.created_at, e.updated_at,
           exists (select 1 from exally.app_invite_uses x where x.uid = e.account_id and x.app = e.app),
           coalesce(u.is_anonymous, false)
      from public.exally_entitlements e join auth.users u on u.id = e.account_id
     order by e.app, u.email;
end $$;

-- 招待の一覧（返しの形は 001 のまま・used_email／used_at は最初に入った人）
create or replace function public.app_invite_list()
returns table (id uuid, app text, created_at timestamptz, expires_at timestamptz,
               used_email text, used_at timestamptz, revoked_at timestamptz)
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  if not public.is_exally_admin() then raise exception 'not admin' using errcode = '42501'; end if;
  return query select i.id, i.app, i.created_at, i.expires_at,
      (select x.email from exally.app_invite_uses x where x.invite_id = i.id order by x.at limit 1),
      (select min(x.at) from exally.app_invite_uses x where x.invite_id = i.id),
      i.revoked_at
    from exally.app_invites i order by i.created_at desc;
end $$;

-- 8 その招待で入った人（管理者だけ）
create or replace function public.app_invite_uses_list()
returns table (invite_id uuid, app text, uid uuid, email text, at timestamptz)
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  if not public.is_exally_admin() then raise exception 'not admin' using errcode = '42501'; end if;
  return query select x.invite_id, x.app, x.uid, x.email, x.at from exally.app_invite_uses x order by x.at;
end $$;

-- 9 権限
revoke all on function public.app_invite_create(text) from public, anon;
revoke all on function public.app_invite_links() from public, anon;
revoke all on function public.app_invite_claim(text, text) from public, anon;
revoke all on function public.app_is_free(text) from public, anon;
revoke all on function public.app_invite_revoke(uuid) from public, anon;
revoke all on function public.app_admin_list() from public, anon;
revoke all on function public.app_invite_list() from public, anon;
revoke all on function public.app_invite_uses_list() from public, anon;
grant execute on function public.app_invite_create(text) to authenticated;
grant execute on function public.app_invite_links() to authenticated;
grant execute on function public.app_invite_claim(text, text) to authenticated;
grant execute on function public.app_is_free(text) to authenticated;
grant execute on function public.app_invite_revoke(uuid) to authenticated;
grant execute on function public.app_admin_list() to authenticated;
grant execute on function public.app_invite_list() to authenticated;
grant execute on function public.app_invite_uses_list() to authenticated;
