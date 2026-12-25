## 設定ファイル

基本構成の設定は 2 ファイルに分けています。

- `.env`
  - Git 管理してよい非秘匿設定
- `.env.secrets`
  - パスワードや接続文字列などの秘匿情報

## `.env`

`.env.example` をコピーして作成します。

```bash
cp .env.example .env
```

```env
# PostgreSQL のメジャーバージョン
POSTGRES_VERSION=18

# pg_rman の取得バージョン
PG_RMAN_VERSION=V1.3.19

# コンテナと PostgreSQL で共通利用するタイムゾーン
APP_TIMEZONE=UTC

# PostgreSQL データディレクトリのマウント先
POSTGRES_VOLUMES_TARGET=/var/lib/postgresql/data

# WAL アーカイブログの配置先
POSTGRES_ARCLOG_PATH=/var/lib/postgresql/arclog

# PostgreSQL 管理者ユーザー名
POSTGRES_USER=postgres

# 初期化時に作成するデータベース名
POSTGRES_DB=postgres

# ホスト認証方式
POSTGRES_HOST_AUTH_METHOD=scram-sha-256

# initdb に渡す追加引数
POSTGRES_INITDB_ARGS="--auth-host=scram-sha-256"

# バックアップ系スクリプトが接続する PostgreSQL ホスト名
BACKUP_DB_HOST=postgres-db

# バックアップ系スクリプトが接続する PostgreSQL ポート番号
BACKUP_DB_PORT=5432

# バックアップ系スクリプトが接続する PostgreSQL ユーザー名
BACKUP_DB_USER=postgres

# Pleasanter コンテナのバージョン
PLEASANTER_VERSION=latest
```

`APP_TIMEZONE` は `postgres-db` と `cron-backup` の両方に渡されます。安全優先の構成では `UTC` を推奨し、Pleasanter の表示タイムゾーンだけを CodeDefiner の `/z "Asia/Tokyo"` で JST に寄せます。

必要に応じて、以下の PostgreSQL 起動オプションも `.env` に追加して上書きできます。

```env
# PostgreSQL の待受アドレス
POSTGRES_LISTEN_ADDRESSES=*

# WAL アーカイブを有効化するか
POSTGRES_ARCHIVE_MODE=on

# WAL レベル
POSTGRES_WAL_LEVEL=replica

# WAL アーカイブ時のコピーコマンド
POSTGRES_ARCHIVE_COMMAND=cp %p /var/lib/postgresql/arclog/%f
```

## `.env.secrets`

`.env.secrets.example` をコピーして作成します。

```bash
cp .env.secrets.example .env.secrets
```

例:

```env
# PostgreSQL の管理者ユーザー postgres のパスワード
POSTGRES_PASSWORD=change_me

# pg_dumpall の 7z 暗号化に使うパスワード
ZIP_PASSWORD=change_me

# S3 同期を有効にする場合は 1 を設定
ENABLE_S3_BACKUP=

# S3 同期に使う AWS アクセスキー
AWS_ACCESS_KEY_ID=

# S3 同期に使う AWS シークレットキー
AWS_SECRET_ACCESS_KEY=

# S3 同期に使う AWS リージョン
AWS_DEFAULT_REGION=ap-northeast-1

# S3 同期先バケット名
S3_TARGET_BUCKET_NAME=

# S3 同期先ディレクトリ名
S3_TARGET_DIRECTORY_NAME=DB_Backup

# CodeDefiner / Pleasanter が PostgreSQL 管理者で接続するための接続文字列
Implem.Pleasanter_Rds_PostgreSQL_SaConnectionString=Server=postgres-db;Database=postgres;UID=postgres;PWD=change_me

# CodeDefiner / Pleasanter が Owner ユーザーで接続するための接続文字列
Implem.Pleasanter_Rds_PostgreSQL_OwnerConnectionString=Server=postgres-db;Database=#ServiceName#;UID=#ServiceName#_Owner;PWD=change_me

# CodeDefiner / Pleasanter が User ユーザーで接続するための接続文字列
Implem.Pleasanter_Rds_PostgreSQL_UserConnectionString=Server=postgres-db;Database=#ServiceName#;UID=#ServiceName#_User;PWD=change_me
```

## Web の `Service.json` を上書きする

標準の起動手順で DB の初期化を済ませ、設定を生成するホストに Node.js 24 を用意します。[README の最短起動手順](../readme.md#最短起動手順)

[`pleasanter/overrides/Service.json`](../pleasanter/overrides/Service.json) に変更する項目を書きます。初期値は空のオブジェクト `{}` です。通知やリマインダーに表示する URL を固定する場合は、`AbsoluteUri` に環境の公開 URL を設定します。[Pleasanter の Service.json 仕様](https://www.pleasanter.org/ja/manual/setup/parameters/service-json/)

```json
{
  "AbsoluteUri": "https://pleasanter.example.com"
}
```

オブジェクトは項目単位で合成し、配列は全体を置き換えます。未知のキーや型の不一致があると生成は失敗します。`AbsoluteUri` は `null` を指定すると、アクセス時の URL が使われます。DB や SMTP の資格情報は環境変数で渡します。

リポジトリ直下で `.env` の `PLEASANTER_VERSION` に検証済みのタグを指定し、対象イメージを取得してから設定を生成します。

```bash
docker compose -f docker-compose.yml pull pleasanter-web
node scripts/generate-pleasanter-service.mjs
```

生成に成功したら、同じローカルイメージで Web コンテナを再作成します。`pleasanter/generated/Service.json` は Web に読み取り専用でマウントされ、Git の追跡対象外です。設定やイメージを更新したときは再生成と再作成を行います。

```bash
docker compose -f docker-compose.yml -f docker-compose.parameters.yml up -d --no-deps --force-recreate --pull never pleasanter-web
```

起動済みの Cloudflare Tunnel を併用する場合は、Web と、Web のネットワークを共有する `cloudflared` を同時に再作成します。[Cloudflare Tunnel の起動手順](./cloudflare-tunnel.md#2-トンネル用サービスを起動する)

```bash
docker compose -f docker-compose.yml -f docker-compose.parameters.yml -f docker-compose.cloudflare-tunnel.yml up -d --no-deps --force-recreate --pull never pleasanter-web cloudflared
```

## `.cloudflared/tunnel-token`

Cloudflare Tunnel を使う場合に作成します。リポジトリ直下の `.cloudflared/tunnel-token` にトンネルトークンの値だけを保存します。Compose のシークレットとして `cloudflared` に読み取り専用で渡されます。[Cloudflare Tunnel で公開する](./cloudflare-tunnel.md)
