# Home ページの仕様

並行して動く Claude Code のセッションの状態を、常に表示しておく 1 枚のページに出す。どのセッションが人を待っているか、何を決めてほしいか、どれが最新かを、ターミナルを開かずに分かるようにする。

## 今回やらないこと

- 止まったエージェントを自動で促す機能
- events.jsonl の分割や古い行の削除
- 既存の報告ごとのページの挙動の変更(Maestri の portal は既定で止めた。下の「報告ごとの portal」の節)(SPEC AMENDMENT、2026-11-18 依頼者承認)
- 疲れや効果の計測
- cmux や herdr の通知との連携
- 認証と、他の端末からの接続
- ターミナルの画面そのものを閉じること(終了させるのは claude のプロセスだけ)
- Kani などによるコードの証明(形式手法は TLA+ のモデル検査と、モデルに沿ったテストまで)

## 構成

- 記録: hook が `~/.local/share/agent-report-gate/events.jsonl` に 1 行ずつ追記する。DuckDB のファイルは作らない。
- 表示: `report-gate serve` が 127.0.0.1 で待ち受け、表示のたびに events.jsonl を DuckDB(メモリ上)で読んで集計する。
- すべて report-gate の Rust バイナリに入れる。ページは埋め込みの HTML と JavaScript。

## 入出力

### hook

SessionStart、UserPromptSubmit、Notification、SessionEnd の 4 つで `report-gate event` を呼ぶ。stop は別の hook ではなく `report-gate stop` が書く(下記)。標準入力の hook JSON から session_id、cwd、hook_event_name を取る。Notification は、許可を求める通知のときだけ記録する。

SessionStart では、親プロセスをたどって最初に見つかった `claude` のプロセス番号と起動時刻も記録する。hook JSON の transcript_path も記録する。(SPEC AMENDMENT、2026-11-18 依頼者承認)

SessionStart では、標準出力に `{"hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"…"}}` を出し、エージェントの文脈に Home 用の一言の書き方を足す。依頼者の CLAUDE.md は変えない。hook JSON の source が compact(会話の圧縮)のときも同じ文脈を出すが、start の行は書かない。圧縮では claude は入れ替わらず、start を書くと状態が idle に戻って作業中の行が表から消えるため。`docs/settings-snippet.json` の SessionStart の matcher に compact を入れているのは、圧縮のあとも文脈を出すためで、記録の行は増えない。追記に失敗しても文脈は出す。ほかの hook は標準出力に何も出さない。(SPEC AMENDMENT、2026-11-18 依頼者承認)

`report-gate stop` は、エージェントを止めてよいと判断したとき(報告が不要か、点検に合格したとき)だけ、出来事 stop を 1 行追記する。報告があれば、その題と件数を同じ行に入れる。不合格でエージェントに作業を続けさせるときは何も書かない。

`report-gate stop` は、どの停止でも、エージェントの返事の最後の 1 行から Home 用の一言を取り出し、人の対応の要否と一言を停止の行に書く。返事は hook JSON の last_assistant_message、なければ会話記録の最後の assistant の文から取る。形は「Home: 要 <一言>」か「Home: 不要 <一言>」で、`Home:` のコロンは全角でもよく、要か不要のあとに空白(全角も可)と、制御文字を含まない 1〜60 字の一言が続く。最後の空でない行がこの形でないときは、止めずに要否不明として書き、一言は書かない。返事のほかの本文は書かない。(SPEC AMENDMENT、2026-11-18 依頼者承認)

`report-gate stop` は、停止の行を書く前に会話記録を読み、裏の作業を待っているかを判定する。待っていれば、停止の行に background を入れる。判定の規則は下の「裏の作業の判定」の節に書く。会話記録を読めないときは、普通の停止として書く。(SPEC AMENDMENT、2026-11-18 依頼者承認)

### events.jsonl の 1 行

| キー | 中身 |
|---|---|
| ts | 追記した時刻(RFC 3339、UTC) |
| session_id | セッション ID |
| cwd | 作業フォルダ |
| event | start / prompt / stop / permission / end / resolved / kill |
| pid, pid_started | start のときだけ。claude のプロセス番号と起動時刻 |
| transcript_path | start のときだけ。hook JSON の transcript_path(会話記録の場所)(SPEC AMENDMENT、2026-11-18 依頼者承認) |
| report_path, report_title, decisions | stop で報告があるときだけ。報告の JSON の path、題、決めてほしいことの件数 |
| report_html | stop で報告があるときだけ。`report-gate stop` が実際に書いた報告のページの path(SPEC AMENDMENT、2026-11-18 依頼者承認) |
| resolves | resolved と kill のときだけ。人が見ていた停止の ts |
| background | stop で裏の作業を待っているときだけ。値は true(SPEC AMENDMENT、2026-11-18 依頼者承認) |
| attention | stop のときだけ。Home 用の一言の要否。yes(要)、no(不要)、unknown(形に合わない、または無い)。キーのない古い行と、ほかの値は unknown として読む(SPEC AMENDMENT、2026-11-18 依頼者承認) |
| note | stop で attention が yes か no のときだけ。エージェントが Home 用に書いた一言(60 字以内)(SPEC AMENDMENT、2026-11-18 依頼者承認) |

プロンプトと返答の本文は書かない。例外は、エージェントが Home 用に書いた最後の 1 行の一言(note)だけ。(SPEC AMENDMENT、2026-11-18 依頼者承認)

### ページ

- `GET /` が Home。`GET /api/sessions` が JSON。ページは 5 秒ごとに取り直す。
- 1 行は 1 セッション。フォルダ名、状態、Home 用の一言、最新の報告の題(報告のページへのリンク)、決めてほしいことの件数、最後の更新からの経過時間を出す。止まっている行の状態には、要否(要、不要、要否不明)を添える。(SPEC AMENDMENT、2026-11-18 依頼者承認)
- 表は 2 段に分け、上を「人を待っている」、下を「人を待っていない」とする。`/api/sessions` の行は、attention、note、waits_for_human(上の段か)を持つ。(SPEC AMENDMENT、2026-11-18 依頼者承認)
- `GET /report/<報告のページの絶対パス>` が報告のページを返す。題のリンクはこの口を指す。返すのは、events.jsonl の停止の行の report_html に記録されたページだけ。リンクは、英数字と `-._~/` 以外のバイトを `%XX` にした絶対パスで、依頼のパスとクエリがこれとバイト単位で一致したときだけ返す。記録にない path、`../` を含む path、別の書き方でエンコードした path、記録にある path の後ろに文字を足したもの(クエリを含む)は 404 にする。(SPEC AMENDMENT、2026-11-18 依頼者承認)
- `POST /api/resolve` と `POST /api/kill` は、session_id と、人が見ていた停止の ts を受け取る。
- ポートは設定の `home_port` で変えられる。

## 状態

セッションごとに、出来事を追記の順に読んで状態を決める。

| 状態 | なる条件 |
|---|---|
| 作業中 | prompt のあと |
| 許可待ち | permission のあと |
| 止まっている | background のない stop のあと。その行の decisions が 1 以上なら「決めてほしいことあり」 |
| 裏で作業中 | background が true の stop のあと。人ではなく、裏の作業の返事を待っている(SPEC AMENDMENT、2026-11-18 依頼者承認) |
| 解決 | 止まっている状態で、最後の stop の ts を resolves に持つ resolved が来たあと。表に出さない |
| 終了 | end のあと、または kill が受理されたあと。表に出さない |

- resolved の resolves が最後の stop の ts と一致しないとき(人が見た後に新しい prompt や stop が来たとき)は無視する。
- 解決のあと prompt が来たら作業中に戻り、表に出る。
- 裏で作業中の状態には resolved と kill を当てはめない。次の prompt か停止が来たら、通常どおり状態が移る。裏の作業の返事で始まるターンでは prompt の hook が呼ばれないので、多くの場合は次の停止で移る。(SPEC AMENDMENT、2026-11-18 依頼者承認)
- 並べる順は次のとおり。同じ順位の中では、最後の更新が新しいものを先に出す。(SPEC AMENDMENT、2026-11-18 依頼者承認)
  1. 決めてほしいことあり(要否によらない)
  2. 許可待ち
  3. 止まっていて、要
  4. 止まっていて、要否不明。見落としを避けるため、人を待つ段に入れる
  5. 止まっていて、不要
  6. 作業中と裏で作業中
- 1 から 4 が「人を待っている」段、5 と 6 が「人を待っていない」段。
- 裏で作業中は作業中と同じ段に、「裏で作業中」と出す。決めてほしいことの件数や要否があっても、上の段には出さない。(SPEC AMENDMENT、2026-11-18 依頼者承認)
- 要否と一言は、今の停止の行のもの。前の停止の要否や一言を引き継がない。(SPEC AMENDMENT、2026-11-18 依頼者承認)
- 12 時間更新がないセッションは表に出さない。
- 許可を出したあと作業が再開しても知らせる hook がないので、許可待ちの表示は次の stop まで残る。

## 終了ボタン

- 止まっている行にだけ出す(解決ボタンも同じ)。裏で作業中の行には出さない。押すと確認のダイアログを出す。
- サーバーは、最後の停止が裏で作業中のセッションへの kill と resolve を 409 で断り、何も追記せず、SIGTERM も送らない。ページがボタンを隠すことには頼らない。(SPEC AMENDMENT、2026-11-18 依頼者承認)
- サーバーは、kill を受けたら、最後の stop の ts と resolves の一致を確かめる。そのうえで、start で記録したプロセス番号のプロセスが、記録した起動時刻の `claude` のままであることを確かめてから、SIGTERM を送る。どれかが合わなければ送らない。
- 送る前に、start で記録した会話記録の末尾を読み、user か assistant の行の timestamp が最後の stop の ts より後なら、作業中とみなして送らない。会話記録の場所の記録がないとき、読めないときも送らない。prompt の行の追記が失われても、作業中の claude に送らないための確認。ファイルの最終更新時刻は使わない。Claude Code は Stop hook のあとにも会話記録へ記録の行を書き足すため。(SPEC AMENDMENT、2026-11-18 依頼者承認)
- 受理したら出来事 kill を追記する。

## 裏の作業の判定

(SPEC AMENDMENT、2026-11-18 依頼者承認)

`report-gate stop` は、会話記録の全体を先頭から順に読み、次の規則で裏の作業を数える。最後のターンだけでなく全体を読むのは、前のターンで裏に起動した subagent がまだ動いていることがあるため。規則は、Claude Code 2.1.32x の実際の会話記録の行の形から決めた。

- 裏の起動: type が user の行で、toolUseResult の status が `async_launched`(Agent を裏で起動したとき)か、toolUseResult に文字列の backgroundTaskId がある(Bash を run_in_background で起動したとき)。その行の tool_result の tool_use_id を、裏の作業の鍵にする。
- 返事が届いた: `<task-notification>` で始まる文字列の中の `<tool-use-id>鍵</tool-use-id>`。この文字列は、type が queue-operation の行の content、type が attachment の行の attachment.prompt、type が user の行の message に現れる。status が completed 以外でも、届いたとみなす。
- 止めた: TaskStop の呼び出しに対する tool_result で、toolUseResult の task_id が、裏の起動の backgroundTaskId か agentId と同じ。TaskStop で止めたときは `<task-notification>` が来ないため、これも返事が届いたのと同じに扱う。
- ScheduleWakeup の予約: ScheduleWakeup の呼び出しに対する tool_result で、toolUseResult に scheduledFor がある。予約は、subtype が `scheduled_task_fire` の system の行か、stop が true の ScheduleWakeup の呼び出しで終わる。
- isSidechain が true の行は使わない。assistant の行に書かれた `<task-notification>` は返事とみなさない。

返事の届いていない裏の起動が 1 つ以上あるか、終わっていない予約があれば、裏の作業を待っているとみなす。

この判定には次の限界がある。

- 判定は Claude Code の会話記録の書き方に依存する。記録の形が変わると判定を外す。外したときは、裏の作業を待っているのに「止まっている」と出て終了ボタンが出るか、待っていないのに「裏で作業中」と出続ける。
- 上の 2 つ以外の形で裏に起動するツール(Workflow、Monitor など)は数えない。
- claude が終わって裏の作業が返事をしないまま同じ会話記録で再開すると、その起動は返事待ちのまま残り、以後の停止がすべて裏で作業中になる。このときは 12 時間で隠れるのを待つか、ターミナルで終える。
- 停止の hook が会話記録を読んだあとに届いた返事は、その停止には入らない。返事で始まる次のターンの停止で反映される。

## 他のサイトから呼ばれないための手当て

- 起動のたびにランダムな合言葉を作ってページに埋め込み、POST にはヘッダーで付けさせる。合言葉が合わない依頼は 403 にする。
- Host と Origin が `127.0.0.1:<port>` か `localhost:<port>` でない依頼は 403 にする。
- 127.0.0.1 だけで待ち受ける。

## 不変条件

- hook は events.jsonl への追記しかせず、失敗しても exit 0 で終える。破ると、ページのせいでエージェントの作業が止まる。
- events.jsonl は追記だけ。破ると、並行する hook の行が消えたり混ざったりする。
- サーバーは DuckDB のファイルを作らない。破ると、ロックの衝突で hook が書けなくなる。
- 最後の出来事が prompt のセッションは、必ず表に出る。破ると、作業中のセッションが見えなくなる。
- 作業中のセッションと、記録と違うプロセスには SIGTERM を送らない。破ると、動いている作業や無関係なプロセスを殺す。
- 裏の作業を待っていると記録したセッションには SIGTERM を送らない。破ると、裏の subagent やコマンドごと止まる。(SPEC AMENDMENT、2026-11-18 依頼者承認)
- プロンプトと返答の本文は保存しない。例外は、エージェントが Home 用に書いた最後の 1 行の一言だけ。破ると、会社の作業内容がログに残る。(SPEC AMENDMENT、2026-11-18 依頼者承認)

## 失敗したとき

- 途中で切れた行は読み飛ばし、件数をページの下に出す。
- サーバーが止まっている間も hook は追記を続け、次の起動で表示される。
- report-gate のバイナリがない PC では、hook スクリプトは何もしない。
- ポートがふさがっていたら、エラーを出して起動を止める。
- events.jsonl がなければ空の表を出す。

## 報告ごとの portal

(SPEC AMENDMENT、2026-11-18 依頼者承認)

Home が入口になったので、報告のページは Home の行の題から開く。報告ごとに Maestri の portal を出す機能は、設定の `portal_command` の既定を空にして止めた。機能は残してあり、設定で `portal_command` を `"maestri"` にすれば戻る。

## 報告の形式の変更

(SPEC AMENDMENT、2026-11-18 依頼者承認)

報告は、Home から詳しく読むときの資料になった。形式を次のように変え、`docs/report-format.md`、`docs/role-orchestrator.md`、点検、ページの描画、テストを合わせた。

- 必須のキー `goal` を足す。人がこの作業で何をしようとしていたか(目的)を 1 文で書く。空か無いときは差し戻す。ページでは結論の上に出す。キー名は、作業の中身(conclusion)と分けて目的を指す短い語として選んだ。
- decisions の question を 40 字以内にする(設定の `question_max_chars`)。超えたら差し戻し、背景は reason か options の effect に移させる。40 にした根拠は次のとおり。
  - 既存の報告 57 件にある question 19 個の長さは、最短 19 字、中央値 54 字、最長 135 字だった。30 字以内に収まるのは 2 個(11%)、40 字以内は 4 個(21%)で、どちらの値でも大半は書き直しになる。
  - 長い question の多くは、背景(ファイル名、経緯)を question に入れている。背景を reason に移すと、対象の名前を残しても 40 字に収まる(例: 135 字の question を書き直した「Notion の項目の source_url を Bulletin に替えるか?」は 40 字)。
  - 30 字にすると、対象の名前(英語の題やファイル名)を入れる余地がなくなり、カードだけでは何を決めるか分からなくなる。40 字なら、モックの最も狭い幅(420px)のカードでも 2 行に収まる。

## 形式手法

`docs/tla/Home.tla` に、2 つのセッション、裏の作業待ちで止まる停止とその再開、不合格で作業を続ける停止、許可待ちからの再開、プロセス番号の使い回し、古い表示を見て押す解決と終了をモデル化し、TLC で全状態を調べる。確かめる性質は次のとおり。

- 最後の出来事が prompt のセッションは表に出る。
- 解決したセッションは、次の prompt まで表に出ない。
- 表に出る決めてほしいことの件数は、今の停止に対応する報告のもの。
- 作業中のセッションに SIGTERM を送らない。
- 受理された終了(kill の行の追記)は、その時点の記録上の最新の停止に対するものである(`KillMatchesCurrentStop`)。(SPEC AMENDMENT、2026-11-18 依頼者承認)
- 裏の作業待ちのセッションに SIGTERM を送らない(`NoKillBackground`)。(SPEC AMENDMENT、2026-11-18 依頼者承認)
- 表に出る要否は、今の停止の行のもの(`AttentionCurrent`)。(SPEC AMENDMENT、2026-11-18 依頼者承認)
- 止まっているセッションで、今の停止の行が要か要否不明なら、人を待つ段に出る(`NeedsHumanOnTop`)。(SPEC AMENDMENT、2026-11-18 依頼者承認)

Rust の状態を決める関数は副作用なしで書き、モデルの遷移を写したテストをランダムな出来事の列で回す。

## 受け入れ基準

| 基準 | 確かめ方 |
|---|---|
| 同時の追記で行が消えたり混ざったりしない | 10 プロセスから `report-gate event` を 1000 回ずつ同時に呼び、10000 行すべてが JSON として読める |
| 状態と並び順が仕様どおり | 用意した events.jsonl で `/api/sessions` が期待どおりの状態と順序を返すテスト |
| モデルの性質が成り立つ | TLC がエラーなしで全状態を調べ終える |
| 実装がモデルと合う | ランダムな出来事の列で、Rust の関数とモデルを写した参照実装の結果が一致するテスト |
| サーバー停止中の記録が残る | サーバーを止めて追記し、起動後のページに出る |
| 実際のセッションで状態が反映される | プロンプト送信で作業中、停止で止まっている、報告の合格で題と件数が、5 秒以内に出る(手で確かめる) |
| 解決ボタンでその行が消える | 押すと resolved が追記され、次の取り直しで行が消える |
| 終了ボタンが claude だけを止める | 押すと claude が終わり、シェルは残る。起動時刻の違うプロセス番号を記録した行では何も送らない |
| 他のサイトから操作できない | 合言葉なし、または Origin が違う POST が 403 になる |
| 本文が残らない | 送ったプロンプトの固有の文字列を events.jsonl で grep して 0 件。返事の本文の固有の文字列も 0 件で、Home 用の一言だけが残る(SPEC AMENDMENT、2026-11-18 依頼者承認) |
| Home 用の一言が届く | SessionStart の hook が additionalContext を出し、圧縮のときは start を書かずに同じ文脈を出すテストが通る。start と prompt のあとに圧縮の SessionStart が来ても、作業中の行が表に残るテストが通る。実際のセッションで、返事の最後に Home の行が書かれ、Home に一言と要否が出る(手で確かめる)(SPEC AMENDMENT、2026-11-18 依頼者承認) |
| 要否で段が分かれる | 要と要否不明の停止が人を待つ段に、不要の停止がその下に並ぶテストが通る(SPEC AMENDMENT、2026-11-18 依頼者承認) |
| 外から接続できない | `lsof -i` で待ち受けが 127.0.0.1 だけ |
| 記録にある報告のページだけを返す | テストで、停止の行に記録された報告のページは 200、記録にない path と、`../` やエンコードや後ろに文字を足して書き換えた path は 404 になる(SPEC AMENDMENT、2026-11-18 依頼者承認) |
| 裏の作業待ちを見分ける | 実際の会話記録と同じ形の行で、裏の起動と ScheduleWakeup を数える判定のテストが通る。裏で作業中の行への resolve と kill が 409 になり、追記も SIGTERM もないテストが通る(SPEC AMENDMENT、2026-11-18 依頼者承認) |
| hook の失敗で作業が止まらない | 追記先を書き込み禁止にして hook を呼び、exit 0 で終わる |
| 依存に既知の脆弱性がない | `cargo audit` が 0 件 |
