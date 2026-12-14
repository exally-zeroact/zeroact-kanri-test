# 招待URL＝1本を何人でも・期限なし＝出来上がりの定め v10（12-14 20時・v8 の上・v9 を置き換え）

## 決まり（司さん 12-14 19時「ずっと使わせろ」・20時「それでええ」・もう訊かない）
- 1本のURLを何人でも使える。期限なし。数を選ばせない。使った人は全員ずっと無料。
- ［招待URLを作る］で1本作る。一覧にそのURLで入った人を並べる。
- ［取り消す］は新しく入るのを止めるだけ。もう入った人は無料のまま（人の一覧で1人ずつ 有料・停止 にできる＝今のまま）。
- 字：釦の上＝「このURLを送ると、受け取った人は何人でも{app}をずっと無料で使えます。止めたい時は［取り消す］。」
- need_clean（入る前からその人の記録が在る→［本人の物と確かめた］待ち）は残す。v8 の本人の確かめ（メールのリンク・パスワード・15秒・他のセッション0・mfa 等）も残す。
- 決めから出る事：何人にも送るので、取り消していないURLは後からもう一度出せる（写す・送る）＝生の字を管理者だけが読める所に置く。

## 測った（12-14 読むだけ・夜に引き直し）両方の倉庫（khaw・tnfw）とも app_invites 0行（used 0・期限切れ 0・取り消し 0）。

## 倉庫＝supabase/003_invite_multi.sql（002 の後）
0. 頭の止め（taiketsu 止め2）：app_invites に used_at の在る行か expires_at <= now() の行が1つでも在れば raise して何も当てない（1人宛ての字が何人でも・ずっと無料に生き返らない）。
1. 期限：expires_at の default と not null を外す・全部 null・check (expires_at is null)。001 の頭の説明（sha256 だけ・expired・used）は 003 の頭に「003 で変わった」と書く。
2. 新しい表 exally.app_invite_uses(invite_id→app_invites on delete restrict（招待を消すと「招待を使っていない」側に倒れて確かめ無しで無料になるので消させない）, app, uid→auth.users on delete cascade, email not null, at, claim_session, pk (invite_id, uid))・索引 (uid, app)・RLS 管理者だけ読む・anon/authenticated/public から revoke（tries と同じ形）。今の used_by の在る行を写す（0行）。
3. app_invites に url_token text（生の字・新しく作る物だけ）。★app_invite_create を作り直して url_token を書く（taiketsu 止め1）★。取り消した時は url_token を null にする（もう出さない）。url_token が null で取り消していない招待（003 の前に作った物）は、画面に URL を出さず「このURLはもう出せません。取り消して作り直してください」と出す（#invite=null を作らない）。読むのは新しい関数 app_invite_links()（管理者だけ・取り消していない物の id と url_token）。app_invite_list の返しの形は変えない（古い画面が動く）。
4. app_invite_claim(text,text)：002 の本文から ①used の行 ②expired の行 を外し、9 の「招待に used_by… を記録」を「app_invite_uses に (invite_id, app, uid, email, now(), session) を入れる（同じ人は上書き）」に替える。他は変えない（003 は 002 の本文から機械で作り、違いがこの3つだけを試験で数える）。招待の行の for update は残す（同じURLの claim は1本ずつ）。
5. app_is_free：「招待を使った」を app_invites.used_by から app_invite_uses (uid, app) に替える（式の意味は同じ＝使った時のアドレスのまま・電話なし・匿名でない・セッションが生きている）。取り消しは見ない＝入った人は無料のまま。
6. app_invite_revoke：`used_at is null` の条件を外す（取り消していない物は全部取り消せる）・url_token を null に。
7. app_admin_list の invited（人の行の「招待」の印）を app_invite_uses から。返しの形は同じ。
8. 作り直す関数＝create・claim・app_is_free・revoke・app_admin_list。新しい関数 app_invite_links()・app_invite_uses_list()（管理者だけ・invite_id, app, uid, email, at）。
9. 権限：新しい関数は public/anon から revoke・authenticated に grant。作り直した関数も同じ行を書く。

## 画面（js/kanri.js）
- 字は上の通り。招待の行＝「作った日・入った人 N人」＋取り消していなければ URL・［送る］［写す］［取り消す］／取り消した物は「取り消し（新しくは入れません）」。行の下に入った人のアドレスを並べる。「使った」「未使用（〜まで）」「切れた」は無くす。日を見ない。
- app_invite_links・app_invite_uses_list が無い倉庫（003 の前）では空として動く。空にするのは「関数が無い」（PGRST202・42883）の時だけ。他のエラーは toast で出す（黙って0人にしない）。e2e-kura.mjs の許すエラーの列にも同じ2つだけ足す。
- URL を作るのは url_token が64桁の16進の時だけ（null なら上の字）。

## 本番の順（v9 止め1）＝①002 を tnfw に当てる（今の本番画面 cc3f44a は返しの形が同じなので動く）②画面 v10 を運ぶ（003 の前でも動く）③003 を当てる（②と③の間に作った招待も 003 の1で期限なしになる）。

## 試験
- invite-kura.sql：㉒を「日を入れられない・取り消し」に／㉛ 2人が同じURLで無料・uses 2行／㉜ 取り消し後の3人目は revoked・前の2人は app_is_free true／㉝ 同じ人がもう一度＝already free・uses 1行のまま／㉞（node の試験・tests/）supabase の 002 と 003 の claim の本文を読み、違いが3か所だけ／㉟ 新しい関数を anon が呼べない。今の倉庫で赤→003→緑を数える。
- 003 で意味が変わる今の試験を書き直す：⑪⑭（used）・⑱（used_by）・㉚（used_email）は uses で数える。④⑩⑮⑯ の「招待は減らさない」（used_at is null）は003 の後いつも真＝uses の行数で数え直す。㊱ create の返しの token と url_token が同じ・取り消すと null／㊲ 頭の止め：使い済みの行を1つ入れた取引で 003 の頭が raise（rollback）。
- scripts/e2e-kura.mjs の掃除（:45・:161 の app_invites の delete）は restrict で落ちる＝先に app_invite_uses を消す順に。
- e2e：字・1本の行に「入った人」・取り消した後も URL を出さない・再読込で URL がまた出る。touch：2人が1本で入る・取り消し・3人目が断られる・前の2人は無料のまま。

## 触る所（規則1）倉庫の形・関数（claim・app_is_free・revoke・一覧）・ログインと権限。お金の数（無料の権利の付け方）は v8 のまま。
