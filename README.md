# Mac Load Bar

macOS のメニューバーで CPU の使用率、Mac の処理待ち、GitHub のマージとリリースの進み具合を確認できます。クリックすると直近12時間のグラフ、メモリ使用量、CPU 負荷の高いアプリが表示されます。

<img src="docs/chart.png" width="336" alt="サンプルデータ。青い折れ線はマージ待ちの件数、水色は未リリースのコミット数。棒は各時間の完了数">

図はサンプルデータです。折れ線は待ち件数、棒は1時間ごとの完了数。右端が最新です。

## 使い始める

Mac に Xcode Command Line Tools と [GitHub CLI](https://cli.github.com/) が必要です。GitHub.com で対象を読めるアカウントを使います。動作確認環境は Apple Silicon、Swift 6.4、Python 3.9 です。

```sh
git clone https://github.com/come2ry/mac-load-bar.git
cd mac-load-bar
gh auth status
# 未ログインの場合は gh auth login
./install.sh cli/cli
```

`cli/cli` を自分の `owner/repository` に変えてください。既定では GitHub Releases の正式リリースを集計します。GitHub Actions を使う場合は、リリースだけを行うワークフローのファイル名を指定します。

```sh
./install.sh owner/repository deploy.yml
```

設定変更も同じコマンドです。アプリは `~/Applications/Mac の負荷.app` に入り、ログイン時に自動起動します。終了はメニュー下部から、アンインストールは `./install.sh remove` で行えます。

## GitHub で内訳を確認する

メニューの「GitHub で確認」からマージ候補、マージ済みの一覧、最新リリース、差分を開けます。リリースの進行中は R の横に ▶ が表示されます。工程名を押すと該当ジョブに移動します。棒グラフをクリックすると対象時間のマージ一覧や、その時間の直近のリリース記録を開きます。記録のない時間帯は一覧か最新の実行を開きます。

## 数字の読み方

| 表示 | 待ち | 完了 /h |
| --- | --- | --- |
| M | 既定ブランチ宛ての公開中のプルリクエスト（下書きを除く） | 直近60分にマージされた件数 |
| R | 最新の正式リリースから既定ブランチまでの追加コミット数 | 直近60分にリリースされた追加コミット数 |

M はレビュー中も含みます。R はリリース間の差分を GitHub の比較機能で数えます。最初のリリースには比較元がないため完了数に加えません。履歴がないときの待ちは「—」です。Actions 指定時は既定ブランチで成功した実行の対象コミットと更新時刻を使います。ステージングや事前ビルドと本番が同じワークフローの場合、下の設定で実行名やジョブ名を指定してください。

Mac の負荷は5秒間隔、GitHub は約2分間隔で更新します。完了数は直近12時間の記録から計算します（リリース履歴は最大100件）。待ち件数は起動後の観測値を保存し、長い欠測は空白にします。取得に失敗したときは前回の値と「!」が表示されます。認証とアクセス権を確認してください。

GitHub への操作は読み取りのみです。集計データと対象名、GitHubの参照URLは `~/Library/Application Support/MacLoadBar/profiles.json` に保存します。アンインストールしてもこのファイルは残ります。

## 独自の集計を使う

`./install.sh --collector /absolute/path/to/collector.py` で自作の集計スクリプトをアプリに組み込めます。ログイン中のユーザー権限で定期実行するため、信頼できるコードだけを使ってください。引数なしで起動し、`~/Library/Application Support/MacLoadBar/metrics.json` を更新します。標準集計も併用する場合は `./install.sh --collector /absolute/path/to/collector.py --config example.json` を使い、配列に `{"name":"独自集計","collector":true}` を加えます。形式は [metrics.py](metrics.py) の measure と [Pipeline.swift](Pipeline.swift) を参照してください。

テストは `/usr/bin/python3 -B -m unittest test_metrics` で実行できます。

## 複数リポジトリと環境ごとの設定

```sh
./install.sh owner/api owner/web
# または example.json を編集してから
./install.sh --config example.json
```

メニューで表示対象を切り替えると次の起動時にも選択を保持します。「設定ファイルを開く」で `~/Library/Application Support/MacLoadBar/settings.json` を編集し、「今すぐ更新」で反映できます。配列の各項目に repo と、必要に応じて表示名 name、対象 branch、待ち対象の label、下書きを含める include_drafts を指定します。同じリポジトリで複数の環境を使うときは異なる name を付けてください。

release の type を指定します。条件はすべて一致したときだけ採用します。正規表現は Python の re.search 形式です。

| type | 設定 |
| --- | --- |
| releases（既定） | tag でタグを絞り込み、include_prereleases でプレリリースを含める。下書きは除外 |
| workflow | workflow にファイル名を指定。成功した実行に対し、event は完全一致、title と job は実行名と成功したジョブ名の正規表現。実行元とリリース対象が違う場合、title の名前付きグループ `(?P<sha>[0-9a-f]{40})` をリリース先コミットに使用 |
| deployment | environment を指定。GitHub Deployments でその環境への成功記録があるコミットを使用 |
| file | path に外部CIが書くローカルJSONファイルを指定。成功したリリースだけを `[{"sha":"40桁のコミットID","time":"2026-01-01T00:00:00Z"}]` の形で保存 |
| none | マージだけを集計 |

表示単位は M が PR、R がコミットです。外部CIでも対象のコードは GitHub.com に置いてください。

### 期間ごとの処理量

グラフの下に直近1時間、24時間、7日、30日で完了したマージのPR数とリリース回数を表示します。カレンダー上の今月や、1時間の実績を引き延ばした予測ではありません。リリースは成功した実行や公開の回数で、グラフの変更件数とは単位が異なります。取得範囲が不足する期間は「—」で示します。独自の集計では periods に4列の配列を渡し、3行の場合はマージしたPR数・リリースしたPR数・リリース回数を順に表示できます。
