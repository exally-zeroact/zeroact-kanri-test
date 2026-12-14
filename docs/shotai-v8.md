# 招待の無料＝出来上がりの定め v8（12-14・管理アプリ・ダイコメと1つの形）
- v4→v5：naoshi の止め A（足場の門が名前任せ）・止め B（約束①が表だけ）を直した＝新しい表 app_invite_apps・約束①を表/storage/edge function に広げた。
- v5→v6：設計前 taiketsu の止め1（途中のメール・電話の変更）・止め2（need_clean・not_ready の後の管理の道に条件が無い）を直した。pw_mark は読む物が無いので外した。
- v6→v7：naoshi の止め（もう無料の客が招待を踏むと 8 の need_clean→tried で今の無料が消える）＝権利の確かめを 4 の前へ・tried は無料を新しく付ける時だけ・tried と ashiba_ok は (app, uid) の別表に。
- v7→v8：設計前 taiketsu の止め1（3b の already free が tries の在る人の claim し直しを止める）・止め2（8 の not_ready が tries を書かない）・止め3（古い claim(text) が残る）を直した。

## 決まり
- 登録はメール＋パスワードが常に同時。招待＝URL→登録→メールのリンクで1回だけ確かめる→claim。
- 無料は claim の時に確かめて記録した事で決める（後でパスワードで入っても消えない）。

## 測った（khaw・使い捨て・残り0・台本 scratchpad/sokutei-v4.mjs・v4b）
- 消したセッションの access JWT：PostgREST の rpc は 200 で通る・GoTrue の GET/PUT /user は 403。
- パスワードの決め直しで他のセッションは消える（残り1）。同時の PUT は先取りの PUT が 0〜135ms 後なら勝つ（10/10）、200ms 以上後は 403（5/5）＝競りの窓は 0.2秒未満。
- auth.users.updated_at はパスワード登録・パスワードで入る・OTP で入る・決め直し の全部で動く。
- p_password の字のログ：khaw・tnfw とも log_statement=ddl・log_min_duration_statement=-1・pgaudit.log=none。
- app_uid_trusted・app_trusted_since を使う policy 0・依存 0（khaw）。
- 消したセッションの JWT：storage の bucket 一覧・object 一覧は 200 で通る（＝storage も policy で止める要る）・GoTrue の POST /factors は 403（台本 sokutei-v5.mjs）。
- auth の設定（両倉庫 /config/auth を読んだ）：secure_email_change true・電話 off・autoconfirm true。先取りの PUT /user {email} は khaw では送るメールが落ちて 500・確かめ待ちは残らなかった（example.com の宛先＝本物の宛先での残り方は測れていない＝7 で必ず見る）（sokutei-v6.mjs）。

## claim(p_token text, p_password text) returns jsonb（definer・例外を投げない）
順に見て、外れたら何も変えずに返す：
1. uid あり・匿名でない・電話が空・jwt の email＝users.email・メールのリンクで1時間以内 → 外れ `need_otp`
2. 今のセッションが auth.sessions に在る（jwt の session_id）→ 外れ `need_otp`
3a. 招待の字：形・在る・止めてない・未使用・期限内 → `bad|revoked|used|expired`（crypt より先）。その app が app_invite_apps に ready で在り、足場の関数が実在する → 外れ `not_ready`（★分からない時は止める側★＝止め A）
3b. ★権利を先に見る★（v7）：disabled→`stopped`・もう free（期限なしか先）★かつ app_invite_tries に (app, uid) の行が無い★→`already free`（★行が在れば素通りして 4〜10 へ＝管理画面で直に free にした行は app_is_free が false なので、claim を通して初めて無料になる★・v8 止め1）・paid→`already paid`（どれも招待は減らさない・何も書かない）。ここを過ぎるのは権利が無い／trial／期限切れ free／tries の在る free の時だけ＝無料を新しく付ける時だけ 4〜10 へ。
4. users を for update・encrypted_password が空でなく crypt が合う → 外れ `need_password`（画面＝決め直す→recover）
5. users.updated_at が 15秒より前 → 外れ `{reason:'wait', sec}`（画面は黙って待って claim し直す）＝【止め3】競りの窓 0.2秒 の 75倍
6. 今以外のセッション 0 → 外れ `need_signout`（画面＝signOut({scope:'others'}) → 5 の待ち → claim）＝【止め4】
7. mfa_factors 0・email 以外の identities 0・★確かめ待ちの変更 0★（users.email_change・phone_change が空、email_change_token_new/current が空、auth.one_time_tokens に email_change_*・phone_change の行 0）→ 外れ `need_clean`＝【止め4】【v6 止め1】
8. ★足場をいつも数える★ app_invite_apps に登録した足場の関数（regprocedure・引数 uuid・返し int）を呼ぶ。>0 → `need_clean`。null や例外 → `not_ready`（★tries に reason `not_ready_ashiba` を書く＝v8 止め2・3a の not_ready とは別★）＝【止め1】（前から使っていた本人もここで止まる＝その app の席が足場の関数を直すか、司さんが ashiba_ok を付けてから本人が claim し直す）
9. 権利を free 期限なしに（3b の後なので 無し／trial／期限切れ free／tries の在る free だけ）。その (app, uid) の tries の行を消す。招待に used_by・used_email・used_at・claim_session を記録。
10. 4 より後の外れが need_clean か 8 の not_ready（reason `not_ready_ashiba`）の時だけ、表 exally.app_invite_tries (app, uid) に reason・at を書く（招待は減らさない・同じ (app, uid) は上書き）＝下の「管理の道」の印。3a の not_ready は何も書かない（権利も変わらない）。

## 表 exally.app_invite_apps（新・止め A）
- app（主キー・形は招待と同じ）・ashiba_fn regprocedure not null・ready_at・checked（約束①〜③を済ませた印の字）。書けるのは管理者の関数 app_invite_app_set だけ・読むのは管理者だけ。
- app_invite_create は ready の行が無い app を断る（insufficient_privilege でなく `not_ready` の例外）。行を足すのは管理アプリの席が、その app の席から①〜③の済みの知らせ（場所つき）を受けて、khaw で先取りの試験が赤→緑になった後だけ。
- 今の行：0（daiko はダイコメ席の済みの後）。

## app_sess_alive() returns boolean（新・definer）
- jwt の session_id が auth.sessions に在り user_id＝uid・not_after が空か先。

## app_is_free(app)（招待の枝だけ変える）
- 権利が free（期限なしか先）かつ（その app の招待を使っていない or（招待を使った・used_email＝今の email・電話空・匿名でない・★app_sess_alive()★））＝【止め2】消えたセッションの1時間の JWT は false。amr は見ない。
- ★app_invite_tries に (app, uid) の行が在り、その uid がその app の招待を使っていない時は false★＝管理画面で権利の行を直に free にしても無料にならない【v6 止め2】。
- app_uid_trusted・app_trusted_since は外す（drop）。

## 管理の道（need_clean・not_ready の後）【v6 止め2】
- 直に無料を付ける道では解かない（上の false で効かない）。解き方は「本人がもう一度 claim を通す」だけ＝4（パスワード）・6（他のセッション0）・7 は毎回また通る。
- not_ready（3a）：何も書かない・権利も変えない。その app の席が約束①〜③を済ませ、app_invite_apps に入った後に本人が claim し直す。
- not_ready_ashiba（8・足場の関数が落ちた）：tries に残る＝直に free にしても false。その app の席が関数を直す、または司さんが ashiba_ok → 本人が claim し直す。
- need_clean（足場）：その app の席が先取りの足場を消す、または司さんが本人の物と確かめて管理画面で app_invite_ashiba_ok(app, uid)（管理者だけ・app_invite_tries のその行に ashiba_ok_at を付ける＝その uid のその app の 8 だけを飛ばす・別の uid には効かない）→本人が claim し直す。
- need_clean（mfa・identities・確かめ待ちの変更）：本人の画面では消せない＝その app の席か司さんが auth の管理で消してから claim し直す。
- 3b の後なので、もう無料（tries 無し）・有料の客が招待を踏んでも tries は書かれず、今の権利は変わらない。tries の在る uid は、司さんが直に free にしても claim を通すまで無料にならない（3b を素通り）。
- 管理画面は tries の行を「招待の確かめ待ち（訳）」で出し、その人の権利の free の釦の横に「招待の確かめが済むまで無料になりません」と出す。

## 招待を使う app への約束（各席が作る・管理アプリは作らない）
- ①★uid を JWT から取る全部の道★で今のセッションが生きている事を確かめる（止め2 の残り・止め B）：本人の表＝restrictive `to authenticated` で `(select public.app_sess_alive())`／storage.objects の policy にも同じ restrictive（`to authenticated`・その app の bucket だけに縛る＝他の app の道を止めない）／Realtime の private channel を使うなら realtime.messages にも同じ／edge function は verify_jwt や getClaims でなく auth.getUser（GoTrue＝消えたセッションは 403）／service_role で uid を受ける道は同じ確かめを自分で。満たさない app は app_invite_apps に入らない＝招待を作れない。
- ②足場を数える関数（definer・引数 uuid・返し int・その uid の表と storage の物の数）を出し、名前を管理アプリへ知らせる。
- ③画面の流れ：#invite → メール＋パスワード → signUp／既に在れば signInWithPassword（落ちたら recover へ）→ 確認のメール（signInWithOtp create_user:false・戻り先に #invite）→ 戻ったらパスワードをもう一度入れて claim → need_password は recover→updateUser（422 same_password はそのまま claim・recovery の戻りの amr は otp を測り済み＝そのセッションで claim してよい）→ wait は待って claim し直す。パスワードは保存しない。claim は POST の rpc だけ（{get:true} にしない＝URL にパスワードを載せない）。need_clean・not_ready は「管理者に連絡してください」（管理の道＝その app の席が直す／司さんが ashiba_ok を付ける→本人が claim し直す）。
- ダイコメ（daiko）：①②③はダイコメ席。麻雀・shuri は今は招待を作らない（app_is_free を読むだけ＝招待の無い人は今まで通り）。

## 001 で消す物（v8 止め3）
- `drop function public.app_invite_claim(text)`（本番 tnfw に在り grant 済み＝{p_token} だけの呼びが古い方へ行き 2・4〜8 を抜ける）。app_uid_trusted・app_trusted_since の drop の前に tnfw の prosrc で呼ぶ物を読む（読むだけ）。
- 残る claim は claim(text,text) だけ。anon には grant しない（authenticated だけ）。

## 表
- exally.app_invites に claim_session uuid（null 可）。今の行 本番 0。
- 新 exally.app_invite_tries（app・uid 主キー・reason・at・ashiba_ok_at・ashiba_ok_by）。書くのは claim と app_invite_ashiba_ok（definer）だけ・読むのは管理者と app_is_free（definer）だけ。claim が通ったらその行を消す。

## 試験（tests/invite-kura.sql を作り直す）
- 1〜9 の各外れ（need_otp 2つ・bad 等・need_password・wait・need_signout・need_clean 3つ・stopped・already 2つ）と通り（free・記録の列）。
- 先取り：招待の後に作った足場で need_clean（★赤で先に足す★）。消えたセッションで app_is_free false。
- 登録の無い app・足場の関数が消えた app は claim が not_ready・create が断る（★赤で先に足す★）。
- 確かめ待ちのメール変更が在る uid は need_clean（★赤で先に足す★）。tries の在る uid は権利を直に free にしても app_is_free false・ashiba_ok の後の claim し直しで true。★足場の在る今の free 客・paid 客が招待を踏んでも already で権利が変わらない（赤で先に足す）★。
- v8：tries の在る uid で直に free→ashiba_ok→claim し直し→true・tries の行が消える（赤から）。足場の関数が例外の app で claim→not_ready・tries に not_ready_ashiba→直に free→false（赤から）。to_regprocedure('public.app_invite_claim(text)') が null（赤から）。

## v7 設計前 taiketsu＝止め3・任意4（12-14・v8 で直した→taiketsu-naoshi 1回）
- 止め1 3b と管理の道がぶつかる：tries の在る uid を司さんが直に free にした後、ashiba_ok→claim し直しても 3b の already free で返り tries が消えず app_is_free は false のまま。直し＝3b の already free は tries が無い時だけ（在れば素通り）・紙から「司さんが直に無料を付ける」の字を消す（8 の注・③）。試験＝tries の在る uid で直に free→ashiba_ok→claim し直し→true（赤から）。
- 止め2 8 の「null や例外→not_ready」と 10 の「not_ready は何も書かない」が食い違う＝足場の関数が落ちた時 tries が書かれず直に free で門を抜ける。直し＝8 から出る not_ready も tries を書く（reason not_ready_ashiba・3a の not_ready とは分ける）。試験＝足場の関数が例外の app で claim→直に free→false。
- 止め3 古い app_invite_claim(text) を消す事が無い（本番 tnfw に在り grant 済み）＝{p_token} だけの呼びが古い方へ行き 2・4〜8 を抜ける。直し＝001 に drop function public.app_invite_claim(text)・試験に「1引数の claim が無い」（赤から）。
- 任意：ashiba_ok に期限・数の印が無い／tries を消す管理の道が claim の通りだけ／used_email を直す管理の道が無い／scripts/e2e-kura.mjs:135 の mahjong 招待は app_invite_apps 0行で赤になる＝作り直し・後片付けに tries／drop の前に tnfw の prosrc で app_uid_trusted を呼ぶ物を読む。
