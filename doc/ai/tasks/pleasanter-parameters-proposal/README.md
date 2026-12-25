# Pleasanter の設定 JSON 管理の検討

Web の `Service.json` から、変更する項目を Git に置き、対象イメージの既定値と合成する方式を導入します。

## 目的

現行の Docker Compose 構成で、Pleasanter の設定変更をレビューし、バージョンアップ時に再現できる管理方法を検討します。

有力案は、**変更する項目だけを Git で管理し、デプロイ時に対象イメージの既定 JSON と合成する**方式です。新しいイメージが持つ既定値を取り込めます。最初の検証対象には Web の `Service.json` を想定します。

## 要件と完了条件

- Web の `Service.json` を対象に、資格情報を含まない差分を Git でレビューできるようにします。実環境の公開 URL は運用時に設定し、リポジトリでは空の差分を初期値にします。
- 選択した Web イメージから生成した JSON を追加 Compose 定義で読み取り専用マウントでき、基本構成および Cloudflare Tunnel 併用構成の検証が通ることを確認します。
- GitHub Actions の push と PR で、Docker イメージや DB を必要としない合成ロジックの単体テストを実行します。

## 実施計画

1. `pleasanter/overrides/Service.json` を用意し、Compose が選んだローカルの Web イメージから既定ファイルを取り出す生成コマンドを実装します。合成が成功した場合に生成済みファイルを更新します。
2. 生成ファイルを Web だけにマウントする `docker-compose.parameters.yml` を追加します。設定を適用するときは、対象イメージを取得してから生成し、同じローカルイメージで Web を再作成します。
3. 合成規則と入力エラーを単体テストで検証します。既存の Runtime Checks に単体テストと Compose の構成検証を追加します。
4. 運用手順を文書化し、ローカルで単体テスト、Compose の構成検証、実イメージからの生成を確認します。結果と未確認事項をこのメモに記録します。

## 現行構成

- `pleasanter-web` は `implem/pleasanter:${PLEASANTER_VERSION}`、`codedefiner` は `implem/pleasanter:codedefiner` を使用しています。Web 側の設定用マウントはコメントアウトされています。公式の読み込み先は Web が `/app/App_Data/Parameters/`、CodeDefiner が `/app/Implem.Pleasanter/App_Data/Parameters/` です。 [基本 Compose 定義](../../../../docker-compose.yml) · [Pleasanter の Docker パラメータ設定手順](https://www.pleasanter.org/ja/manual/setup/installation/running-with-docker/change-parameters-at-docker-image/)
- PostgreSQL の接続文字列は `.env.secrets` から渡します。CodeDefiner の初期化では `/l "ja"` と `/z "Asia/Tokyo"` を指定しています。これらの引数で CodeDefiner は `Service.json` の言語とタイムゾーンを書き換えます。 [設定ファイル](../../../configuration.md) · [README の初期化手順](../../../../readme.md#3-db-定義を初期化) · [CodeDefiner の Docker 実行手順](https://pleasanter.org/en/manual/setup/installation/running-with-docker/getting-started-pleasanter-docker/)
- Cloudflare Tunnel を使う構成では、`cloudflared` は Web のネットワーク名前空間を共有し、`127.0.0.1:8080` に転送します。トンネルトークンは Compose のシークレットとしてファイルで渡します。 [Cloudflare Tunnel の構成](../../../cloudflare-tunnel.md) · [Cloudflare Tunnel 用 Compose 定義](../../../../docker-compose.cloudflare-tunnel.yml)

## 調査した管理方式

- **変更した JSON ファイルを丸ごと管理して個別にマウントする。** 柴田さんの記事では、対象バージョンのイメージから `Service.json` を取り出す例を示しています。他の既定ファイルはイメージから読み込まれます。更新時は置き換え対象の各ファイルを新バージョンの既定値から作り直します。同記事の実運用では、この作業を変更項目だけの自動合成にしています。 [複数のプリザンターを1台に相乗りさせる](https://qiita.com/lamo-shibata/items/bdb6bbba452f3a1f2f69) · [Pleasanter の Docker 更新手順](https://pleasanter.org/ja/manual/version-up-pleasanter-docker)
- **変更したファイルを設定専用ボリュームにコピーする。** sugarkeys さんの記事は、公式マニュアルに沿って Web と CodeDefiner にそれぞれ設定用ボリュームを用意しています。拡張ファイルも同じ仕組みで配布できます。反映手順にはボリュームの再作成が含まれます。初回にコピーされた既定値はボリュームに残るため、更新時にも再生成が必要です。 [Docker版プリザンターを、コンテナの外にあるPostgreSQLへつなぐ](https://qiita.com/sugarkeys/items/7923ca8a2991710195c7) · [Pleasanter の Docker パラメータ設定手順](https://www.pleasanter.org/ja/manual/setup/installation/running-with-docker/change-parameters-at-docker-image/) · [Docker ボリュームの仕様](https://docs.docker.com/engine/storage/volumes/)
- **変更した項目を対象イメージの既定値と合成する。** 日本仮想化技術の記事は `jq` を使った実装例です。例の `jq -s add` はトップレベルでオブジェクトを合成します。ネストした項目にも対応する場合は、オブジェクト・配列・`null` の扱いを定める必要があります。 [PleasanterをDockerで運用する際のパラメータ問題について](https://devops-blog.virtualtech.jp/entry/20260114/1768367220)
- **管理画面で編集する。** 公式のパラメータ管理機能は変更を DB に保存します。運用中に画面から変更する要件に適しています。今回の提案では、Git の履歴から設定を再現することを優先します。 [Pleasanter のパラメータ管理機能](https://pleasanter.org/ja/manual/managers-guide/manage-parameter/)

## 導入案

### 1. Web の設定を１ファイルから始める

公開 URL を固定したい環境を例として、`pleasanter/overrides/Service.json` に変更する項目を置きます。`AbsoluteUri` は通知やリマインダーに記載する URL の生成に使われます。 [Service.json の仕様](https://pleasanter.org/ja/manual/setup/parameters/service-json/)

```json
{
  "AbsoluteUri": "https://pleasanter.example.com"
}
```

1. 本番では `PLEASANTER_VERSION` に検証済みのバージョンを指定します。そのイメージから既定の `Service.json` を取得し、差分と合成した完全な JSON を生成します。生成物は Git の追跡対象外に置きます。
2. 設定用の Compose 追加ファイルで、生成した `Service.json` を Web の `/app/App_Data/Parameters/Service.json` に読み取り専用でバインドマウントします。ファイル単位でマウントすれば、ほかの設定ファイルや拡張用ディレクトリをイメージから読み込めます。 [Docker のバインドマウント仕様](https://docs.docker.com/engine/storage/bind-mounts/)
3. 差分のキーを対象バージョンの既定ファイルと照合し、未知のキーや互換性のない型を検出したら生成を中断します。オブジェクトは項目単位で合成し、配列は全体を置き換えます。明示的な `null` は、対象項目が受け付ける場合に設定値として扱います。

### 2. 共通設定が必要になったら CodeDefiner に適用する

Web と CodeDefiner が参照する項目は、同じ差分をそれぞれのイメージの既定値に適用します。生成した CodeDefiner 用の `Service.json` は実行ごとに書き込み可能なコピーを用意します。これにより、既存の `/l` と `/z` が書き込める状態で DB を初期化できます。Web のバージョンと検証済みの CodeDefiner イメージのダイジェストを更新記録に残すと、同じ組み合わせを再現できます。 [CodeDefiner の書き込みに関する運用事例](https://qiita.com/lamo-shibata/items/bdb6bbba452f3a1f2f69) · [公式イメージのタグ](https://hub.docker.com/r/implem/pleasanter/tags)

### 3. 資格情報は既存の受け渡し方法を使う

DB 接続文字列は `.env.secrets` を使います。SMTP の資格情報を追加する場合も、対応する環境変数で渡します。`Rds.json` や `Mail.json` で環境変数に委ねる項目は `null` にします。両方に値がある場合、JSON の値が優先されるためです。Cloudflare のトークンは `.cloudflared/tunnel-token` から渡します。 [Rds.json](https://pleasanter.org/ja/manual/rds-json) · [Mail.json](https://www.pleasanter.org/ja/manual/mail.json) · [資格情報をシステム環境変数に登録する](https://www.pleasanter.org/ja/manual/setup/parameters/credentials-in-environment-variables/) · [Cloudflare Tunnel の設定手順](../../../cloudflare-tunnel.md)

## 実装時の確認項目

1. `make lint` と、基本構成・設定追加構成・設定追加と Cloudflare Tunnel の併用構成の `docker compose config --quiet` を実行します。
2. 対象イメージから生成した JSON を既定ファイルと比較し、指定した項目と差分が一致することを確認します。次回のイメージ更新でも再生成し、新しい既定値が反映されることを確認します。
3. 検証専用の Compose プロジェクトで既存のログイン確認を使い、`AbsoluteUri` を設定した場合は通知などに生成される URL を確認します。CodeDefiner への適用時は `/l` と `/z` を付けた初期化も確認します。 [既存の起動検査](../../../../tests/pleasanter-smoke.sh)
4. Cloudflare Tunnel を併用する場合は、Web の再作成後に公開 URL から HTTPS でログインできることを確認します。 [Cloudflare Tunnel の運用手順](../../../cloudflare-tunnel.md)

## 実装と検証結果

設定生成と Compose の追加定義を実装しました。適用コマンドは設定ファイルの手順に記載しています。[Web の Service.json を上書きする](../../../configuration.md#web-の-servicejson-を上書きする)

- `node --test tests/pleasanter-service.test.mjs` は 9 件すべて通過しました。既定値の引き継ぎ、オブジェクトと配列の合成、`null`、UTF-8 BOM、入力エラーを確認しました。push と PR で同じコマンドを実行するジョブを追加しました。[Runtime Checks](../../../../.github/workflows/runtime-checks.yml)
- `docker compose config --quiet` は基本構成、設定追加構成、設定追加と Cloudflare Tunnel の併用構成、HTTPS 構成、HTTPS と Geo の併用構成で通過しました。
- 検証用コピーとサンプルの `.env.secrets` を使い、`node scripts/generate-pleasanter-service.mjs` でローカルの `implem/pleasanter:latest` から生成しました。空の差分で生成したファイルと比較し、差分が `AbsoluteUri` だけになることと、未知のキーで失敗しても前回の生成物が残ることを確認しました。
- 設定追加 Compose と動的 Web ポートを指定した専用プロジェクトで `bash tests/pleasanter-smoke.sh` を実行しました。DB の初期化、ログイン画面の HTTP 200、DB 再作成後のデータ保持、実コンテナの読み取り専用マウントと `AbsoluteUri` を確認しました。[起動検査](../../../../tests/pleasanter-smoke.sh)
- `make lint` と同じ `docker compose run --rm devtools ./scripts/lint.sh` で、Compose、hadolint、ShellCheck、Markdown の検査は通過しました。`yamllint` は作業ツリーにある既存の `docker-compose.yml` と `docker-compose.https-portal.yml` の CRLF 改行で失敗しました。

GitHub Actions 上の実行結果は push 後に確認します。通知の送信と Cloudflare Tunnel 経由の HTTPS ログインは、対象環境に適用するときの確認項目です。

## 判断履歴

- 2026-12-25 に、設定方式の選定と検証を継続できるよう、既存の提案をタスク別ディレクトリの `README.md` に移しました。
- 2026-12-25 に、Web の差分合成方式を初回実装に採用しました。適用先を Web に限定し、CodeDefiner の設定が必要になった時点で書き込み可能なコピーの運用を検討します。
