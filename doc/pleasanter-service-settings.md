# Pleasanter Web の設定を上書きする

Pleasanter Web の `App_Data/Parameters` にある JSON ファイルを上書きできます。変更する項目を `pleasanter/overrides/` に同名の JSON ファイルとして保存すると、使用する Pleasanter イメージの既定値と合成されます。差分ファイルを置いた設定だけが Web に読み取り専用でマウントされます。[Pleasanter の Docker パラメータ設定手順](https://www.pleasanter.org/ja/manual/setup/installation/running-with-docker/change-parameters-at-docker-image/)

## 準備

- PostgreSQL と Pleasanter Web を起動し、ログインできることを確認します。[最短起動手順](../readme.md#最短起動手順)
- ホストに Docker と Docker Compose を用意し、コマンドはリポジトリのルートで実行します。設定生成には `devtools` コンテナ内の Node.js を使います。
- `.env` の `PLEASANTER_VERSION` に、対象環境で使う検証済みのタグを指定します。起動時に `-p` でプロジェクト名を指定した場合は、生成・適用・確認でも同じ名前を指定します。

## 1. 変更する項目を書く

`pleasanter/overrides/` の直下に、変更したい設定ファイルと同じ名前で差分を保存します。ファイル名とキーの大文字・小文字はイメージ内の設定に合わせます。

通知やリマインダーのリンクを公開 URL に統一するには、既存の [`pleasanter/overrides/Service.json`](../pleasanter/overrides/Service.json) に `AbsoluteUri` を設定します。例の URL を、利用者が実際にアクセスする URL に置き換えてください。Cloudflare Tunnel で公開している場合は、公開ホスト名の `https://` URL を使います。[Pleasanter の Service.json 仕様](https://www.pleasanter.org/ja/manual/setup/parameters/service-json/)

```json
{
  "AbsoluteUri": "https://pleasanter.example.com"
}
```

リマインダーも有効にする場合は、同じディレクトリに `BackgroundService.json` を追加します。次の生成で両方のファイルが適用対象になります。[プリザンターのリマインダー機能を有効化する](https://pleasanter.org/ja/manual/setup/additional/notifications/reminder/)

```json
{
  "Reminder": true
}
```

オブジェクトの項目は個別に合成され、配列は丸ごと置き換わります。既定値が `null` の項目には、対象項目の仕様で指定されている型の値を使ってください。DB の接続文字列や SMTP の資格情報は環境変数で管理します。[設定ファイル](./configuration.md)

## 2. 適用する設定ファイルを生成する

初回とイメージの更新時は、対象の Web イメージを取得します。設定だけを変更し、同じイメージが手元にある場合は、生成コマンドから実行できます。

```bash
docker compose -f docker-compose.yml pull pleasanter-web
```

イメージを取得できたら、`devtools` コンテナで設定を生成します。`devtools` のイメージが手元にない場合は、自動でビルドされます。既存のイメージを更新する手順は開発環境のガイドを参照してください。[devtools の Node.js を更新する](./development.md#devtools-の-nodejs-を更新する)

```bash
docker compose -f docker-compose.yml run --rm --no-deps -T -e PLEASANTER_VERSION --entrypoint node devtools scripts/generate-pleasanter-parameters.mjs
```

成功すると `Generated pleasanter/generated/compose.json` に続いて対象ファイル名が表示されます。ホストと共有している `pleasanter/generated/` に合成した JSON と Compose のマウント定義が保存されます。このディレクトリは Git の追跡対象外です。生成に失敗した場合は、原因を修正して生成し直してから適用に進んでください。

## 3. Web に適用する

運用中の構成に合うコマンドを実行します。Web コンテナを再作成する間は接続が途切れます。

### 基本構成

```bash
docker compose -f docker-compose.yml -f docker-compose.parameters.yml up -d --no-deps --force-recreate --pull never pleasanter-web
```

HTTPS-PORTAL を併用する場合は、既存の HTTPS 用 Compose 定義に `docker-compose.parameters.yml` を追加します。HTTPS の構成手順は [SSL で起動する](./ssl.md) を参照してください。

### Cloudflare Tunnel を併用する場合

起動済みの `cloudflared` は Web とネットワークを共有するため、両方を再作成します。トンネルも初めて設定する場合は、先にトンネルの起動手順を済ませます。[Cloudflare Tunnel で公開する](./cloudflare-tunnel.md#2-トンネル用サービスを起動する)

```bash
docker compose -f docker-compose.yml -f docker-compose.parameters.yml -f docker-compose.cloudflare-tunnel.yml up -d --no-deps --force-recreate --pull never pleasanter-web cloudflared
```

## 4. 反映を確認する

`AbsoluteUri` を設定した場合は、Web コンテナに読み込ませたファイルに指定の URL が入っていることを確認します。次のコマンドは Cloudflare Tunnel を併用する場合も使えます。

```bash
docker compose -f docker-compose.yml -f docker-compose.parameters.yml exec -T pleasanter-web grep -F AbsoluteUri /app/App_Data/Parameters/Service.json
```

普段使う URL で Pleasanter にログインします。通知やリマインダーを運用している場合は、テスト通知などのリンクが指定した URL から始まることも確認します。

## 設定を変更する・既定値に戻す

設定を変えるときは、差分ファイルを編集し、生成から反映確認までを繰り返します。Pleasanter のバージョンを変えるときは、対象イメージの取得からやり直します。

項目をイメージの既定値に戻すには、差分ファイルからその項目を削除して生成・適用します。ファイル全体を既定値に戻すには、`pleasanter/overrides/` から同名の差分ファイルを外して生成・適用します。`AbsoluteUri` に `null` を指定すると、アクセス時の URL が通知などに使われます。

## 適用できないとき

| 症状                                              | 確認すること                                                                                                     |
| ------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------- |
| `No such image` と表示される                      | `.env` のタグを確認し、そのイメージを取得してから生成し直します。                                                |
| `overrides is not valid JSON` と表示される        | 差分ファイルの引用符やカンマを確認します。JSON ではコメントや末尾のカンマは使えません。                          |
| `Could not copy` と表示される                     | 差分ファイルと同じ名前の JSON が、対象イメージの `App_Data/Parameters` にあるか確認します。                      |
| `Unknown … key` と表示される                      | キーのつづり、大文字と小文字、対象バージョンで使える項目かどうかを確認します。                                   |
| `Incompatible … type` と表示される                | エラーが示す型に値を合わせます。例えば `false` は真偽値、`"false"` は文字列です。                                |
| `compose.json` やマウント元が見つからない         | 設定を生成し、`pleasanter/generated/compose.json` ができたことを確認してから適用し直します。                     |
| 再作成後に Cloudflare Tunnel からアクセスできない | Cloudflare Tunnel 用の適用コマンドで `pleasanter-web` と `cloudflared` の両方を再作成し、公開 URL で確認します。 |
