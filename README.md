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

`cli/cli` を自分の `owner/repository` に変えてください。既定では GitHub Releases の正式リリースを集計します。GitHub Actions を使う場合は、本番配備だけを行うワークフローのファイル名を指定します。

```sh
./install.sh owner/repository deploy.yml
```

設定変更も同じコマンドです。アプリは `~/Applications/Mac の負荷.app` に入り、ログイン時に自動起動します。終了はメニュー下部から、アンインストールは `./install.sh remove` で行えます。

## 数字の読み方

| 表示 | 待ち | 完了 /h |
| --- | --- | --- |
| M | 既定ブランチ宛ての公開中のプルリクエスト（下書きを除く） | 直近60分にマージされた件数 |
| R | 最新の正式リリースから既定ブランチまでの追加コミット数 | 直近60分にリリースされた追加コミット数 |

M はレビュー中も含みます。R はリリース間の差分を GitHub の比較機能で数えます。最初のリリースには比較元がないため完了数に加えません。履歴がないときの待ちは「—」です。Actions 指定時は既定ブランチで成功した実行の対象コミットと更新時刻を使います。ステージングや事前ビルドと本番が同じワークフローの場合、成功だけでは区別できません。

Mac の負荷は5秒間隔、GitHub は約2分間隔で更新します。完了数は直近12時間の記録から計算します（リリース履歴は最大100件）。待ち件数は起動後の観測値を保存し、長い欠測は空白にします。取得に失敗したときは前回の値と「!」が表示されます。認証とアクセス権を確認してください。

GitHub への操作は読み取りのみです。集計データと対象名は `~/Library/Application Support/MacLoadBar/metrics.json` に保存します。アンインストールしてもこのファイルは残ります。

## 独自の集計を使う

`./install.sh --collector /absolute/path/to/collector.py` で自作の集計スクリプトをアプリに組み込めます。ログイン中のユーザー権限で定期実行するため、信頼できるコードだけを使ってください。引数なしで起動し、上記のファイルを更新します。形式は [metrics.py](metrics.py) の collect と [Pipeline.swift](Pipeline.swift) を参照してください。

テストは `/usr/bin/python3 -B -m unittest test_metrics` で実行できます。
