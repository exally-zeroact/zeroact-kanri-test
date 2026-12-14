// tests/shotai-v10.test.mjs — docs/shotai-v10.md の ㉞・㊲ を字で数える（倉庫は要らない）。
// ㉞ 003 の claim は 002 の claim から ①used ②expired の行を外し ③招待への記録を app_invite_uses へ替えた物だけ（他の行は1字も違わない）
// ㊲ 003 の頭の止めの字が tests/invite-kura.sql の㊲で試している字と同じ
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');
const rd = (f) => fs.readFileSync(path.join(root, f), 'utf8').replace(/\r\n/g, '\n');
let bad = 0;
const check = (name, ok, more) => { console.log(`${ok ? '緑' : '赤'} ${name}${ok ? '' : ' ' + (more || '')}`); if (!ok) bad++; };

function claimBody(src) {
  const head = 'create or replace function public.app_invite_claim(p_token text, p_password text)';
  const a = src.indexOf(head);
  if (a < 0) return null;
  const s = src.indexOf('$$', a), e = src.indexOf('$$', s + 2);
  return src.slice(s + 2, e).split('\n');
}
// 行の差（LCS）＝消えた行と足された行
function diff(x, y) {
  const n = x.length, m = y.length, L = Array.from({ length: n + 1 }, () => new Int32Array(m + 1));
  for (let i = n - 1; i >= 0; i--) for (let j = m - 1; j >= 0; j--) L[i][j] = x[i] === y[j] ? L[i + 1][j + 1] + 1 : Math.max(L[i + 1][j], L[i][j + 1]);
  const del = [], add = []; let i = 0, j = 0;
  while (i < n && j < m) { if (x[i] === y[j]) { i++; j++; } else if (L[i + 1][j] >= L[i][j + 1]) del.push(x[i++]); else add.push(y[j++]); }
  while (i < n) del.push(x[i++]); while (j < m) add.push(y[j++]);
  return { del, add };
}

const b2 = claimBody(rd('supabase/002_invite_v8.sql')), b3 = claimBody(rd('supabase/003_invite_multi.sql'));
check('㉞ claim の本文が 002・003 の両方に在る', !!(b2 && b3));
if (b2 && b3) {
  const { del, add } = diff(b2, b3);
  const wantDel = [
    "  if v_inv.used_at is not null then return jsonb_build_object('ok', false, 'reason', 'used'); end if;",
    "  if v_inv.expires_at <= now() then return jsonb_build_object('ok', false, 'reason', 'expired'); end if;",
    "  update exally.app_invites set used_by = v_uid, used_email = lower(v_u.email), used_at = now(), claim_session = v_sid",
    '   where id = v_inv.id;',
  ];
  const wantAdd = [
    '  insert into exally.app_invite_uses (invite_id, app, uid, email, at, claim_session)',
    '    values (v_inv.id, v_inv.app, v_uid, lower(v_u.email), now(), v_sid)',
    '    on conflict (invite_id, uid) do update set email = excluded.email, at = excluded.at, claim_session = excluded.claim_session;',
  ];
  check('㉞ 消えた行は used・expired・招待への記録の4行だけ', JSON.stringify(del) === JSON.stringify(wantDel), JSON.stringify(del));
  check('㉞ 足された行は app_invite_uses へ入れる3行だけ', JSON.stringify(add) === JSON.stringify(wantAdd), JSON.stringify(add));
  check('㉞ for update・need_clean・本人の確かめは 003 に残る',
    ['for update', 'need_clean', 'need_password', 'need_signout', 'app_sess_alive', "'wait'"].every((w) => b3.join('\n').includes(w)));
}

const s3 = rd('supabase/003_invite_multi.sql');
const m = s3.match(/do \$h\$[\s\S]*?end \$h\$/);
const kura = rd('tests/invite-kura.sql');
check('㊲ 003 の頭の止めが在り、一番先（表を変える前）', !!m && s3.indexOf(m[0]) < s3.indexOf('alter table'));
check('㊲ 頭の止めの字が invite-kura.sql の㊲と同じ（2回）', !!m && kura.split(m[0]).length - 1 === 2);

console.log(`\n${bad ? '赤' : '緑'} shotai-v10 ${bad}本赤`);
process.exit(bad ? 1 : 0);
