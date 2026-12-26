## 開発環境

Lint / Format 用の作業コンテナをビルド:

```bash
make devtools-build
```

Lint:

```bash
make lint
```

Format:

```bash
make format
```

必要なら作業コンテナにシェルで入る:

```bash
make devtools-shell
```

`hadolint`、`shellcheck`、`yamllint`、`shfmt`、`markdownlint-cli2`、`prettier` は `devtools/Dockerfile` でまとめて入ります。ホスト側にこれらを直接インストールする必要はありません。

`make lint` の中では `docker compose config` も実行するため、作業コンテナには Docker ソケットをマウントしています。

## devtools の Node.js を更新する

`devtools` は公式イメージの `node:26-alpine` から Node.js と npm を取り込みます。Node.js 26 は LTS で、サポート終了は 2029 年 4 月 30 日の予定です。メジャーバージョンを 26 に固定し、再ビルド時に 26 系の更新を取り込みます。[Node.js のリリース計画](https://github.com/nodejs/Release#release-schedule)

手元の `devtools` イメージを更新する場合は、リポジトリのルートで実行します。

```bash
docker compose -f docker-compose.yml build --pull devtools
```

## Pleasanter の設定生成のテスト

GitHub Actions の Runtime Checks と同じ `devtools` コンテナで、単体テストと Compose の構成検証を実行できます。最短起動手順の手順 1 で設定ファイルを用意し、リポジトリのルートで実行します。[設定ファイルを用意する](../readme.md#1-設定ファイルを用意)

```bash
docker compose -f docker-compose.yml run --rm --no-deps -T --entrypoint node devtools --test tests/pleasanter-parameters.test.mjs tests/pleasanter-parameters-compose.test.mjs
```

テスト用の JSON からマウント定義を生成し、`devtools` 内の Docker Compose CLI で検証します。
