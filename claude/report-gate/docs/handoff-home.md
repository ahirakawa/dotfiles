# 引き継ぎ: Home ページの実装

## やること

`docs/spec-home.md` の仕様どおりに、report-gate の Home ページを実装する。仕様は依頼者の承認済み(途中で 2 か所を SPEC AMENDMENT として直し、反映済み)。受け入れ基準は仕様の末尾の表。

## ここまでに済んだこと

- 仕様: `docs/spec-home.md`
- TLA+ のモデル: `docs/tla/Home.tla`、設定は `Home.cfg`(UseLock = TRUE)と `Home_unlocked.cfg`(UseLock = FALSE)
- TLC の結果
  - Home.cfg: 3,092,864 状態を調べてエラーなし(MaxLog = 7、セッション 2 つ)
  - Home_unlocked.cfg: NoKillWorking が破れる反例が出る。サーバーが確認したあと、署名前に新しいプロンプトの hook が追記して作業中になり、そこへ SIGTERM が届く。これが、終了ボタンの確認から送信までを hook の追記と同じロックの中で行う根拠
  - モデルの前提: 確認から送信までの間に OS がプロセス番号を使い回さない(Reuse の guard に明記)
  - 2026-11-18 に性質 KillMatchesCurrentStop(受理された終了は、その時点の記録上の最新の停止に対するもの)を足して回し直した結果
    - Home.cfg: エラーなし。生成 10,538,611、異なる状態 3,092,864、深さ 20
    - KillOk から lastStop の一致を外したモデル(/tmp に置いたコピー): KillMatchesCurrentStop の反例が出る。停止 3 を表示したまま prompt と停止 5 が追記され、そのあと停止 3 を指す終了が受理されて kill の行が追記される(13 状態)
    - Home_unlocked.cfg: KillMatchesCurrentStop の反例が先に出る(生成 31,503、異なる状態 17,275 の時点)。ロックがないと、確認と送信の間に prompt と新しい停止が入る
    - Home_unlocked.cfg から KillMatchesCurrentStop を外したもの: 従来どおり NoKillWorking の反例が出る(生成 124,067、異なる状態 66,114 の時点)。確認のあと、送信の前に prompt の hook が追記して作業中になり、そこへ SIGTERM が届く(11 状態)。ロックの根拠は変わっていない
  - 2026-11-18 に、裏の作業待ちの状態を足して回し直した結果。足したのは、停止の行の bg、遷移 StopBackground(裏の作業待ちで止まる)と BgDone(返事が届き、hook なしでターンが始まる)、性質 NoKillBackground(裏の作業待ちのセッションに SIGTERM を送らない)。モデルでは裏で作業中の行でもボタンを押せるようにし、ページがボタンを隠さなくても、サーバーの確認(Killable = {"stopped"})と解決の拒否だけで守れることを確かめた。MaxLog は 7 のまま
    - Home.cfg: エラーなし。生成 35,618,591、異なる状態 10,121,104、深さ 23
    - Killable に "background" を足し、終了の確認で裏の作業待ちを拒まないモデル(/tmp/tlc-bg-a に置いたコピー、設定は Home.cfg): NoKillBackground の反例が出る(生成 18,217、異なる状態 10,345 の時点、9 状態)。start、prompt、裏の作業待ちの停止のあと、ページが取り直し、その停止への終了が確認を通って SIGTERM が届く
    - Home_unlocked.cfg は今回は回していない
  - 2026-11-18 に、停止の行の要否(Home 用の一言)を足して回し直した結果。停止の行に a(yes、no、unknown)を足した。Step で、停止のたびに att を今の行の a に置き換える。上の段の条件 WaitsTier と、性質 AttentionCurrent(表に出る要否は今の停止のもの)、NeedsHumanOnTop(止まっていて、今の停止が要か要否不明なら上の段)を足した。MaxLog は 7 のまま
    - 足す前の形にあたるモデル(/tmp/tlc-att-a に置いたコピー): 停止の a が unknown のとき、att を前の値のまま残す。AttentionCurrent の反例が出る(生成 24,108、異なる状態 14,516 の時点、10 状態)。要と書いた裏の作業待ちの停止のあと、裏の作業が終わって再開し、次の停止が要否不明で書かれると、前の停止の「要」が残る
    - Home.cfg: エラーなし。生成 347,417,151、異なる状態 99,738,568、深さ 23。手元で 11 分 9 秒かかった
- 道具
  - Java: `/opt/homebrew/opt/openjdk/bin/java`(openjdk 27.0.1.0.3。PATH には入れていない)
  - TLA+: `~/.local/share/tla/tla2tools.jar`(v1.7.4)。`-mail` は使わない
  - 実行例: `$J -XX:+UseParallelGC -cp ~/.local/share/tla/tla2tools.jar tlc2.TLC -workers auto -metadir /tmp/tlc-home -config Home.cfg Home.tla`
  - `cargo audit`(0.23.0)は導入済み

## 実装で守ること

- すべて report-gate の Rust バイナリに入れる(`report-gate event`、`report-gate serve`)。ページは埋め込みの HTML と JavaScript
- 足すクレートは最新の版にし、`cargo audit` で 0 件を確かめる
- events.jsonl への追記と、終了ボタンの確認から SIGTERM までは、同じファイルロック(flock)の中で行う
- 状態を決める関数は副作用なしで書き、`Home.tla` の Step と同じ規則にする。モデルを写した参照実装との一致をランダムな出来事の列でテストする
- モデルの性質が形だけで成り立っていないかを確かめる。たとえば Step の resolved の条件を外したモデルで TLC を回し、PromptShown か ResolvedStaysHidden が破れることを見る(まだやっていない)
- git の push はしない

## 依頼者の判断待ち(着手前に確認すること)

dotfiles に、依頼者の未コミットの変更がある(11/11 付け。`src/gate.rs`、`src/check.rs`、`src/config.rs`、`tests/gate.rs`、`config.default.json`、`README.md`、`docs/report-format.md` ほか)。中身は、報告を求める条件を「編集ファイル 3 個以上かツール 20 回以上」にしたもの。Home の実装でも `gate.rs` と `config.rs` を触るので、混ざらないように、先にコミットするかどうかを依頼者が決める。決まるまでは、これらのファイルに触らない。新しいファイル(状態を決める関数、event、serve)と `main.rs`、`Cargo.toml` は進めてよい。

## まだ確かめていないこと

- hook の子プロセスから親をたどって `claude` に行き着くことは、Bash ツールの子プロセスでは確かめた。hook の子プロセスでは確かめていない
- `REPORT_GATE_MODE=off` のとき `report-gate stop` がどこで抜けるか。off でも stop の行は書く必要がある
- Claude Code が SIGTERM で SessionEnd の hook を呼ぶか
