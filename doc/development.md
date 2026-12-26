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

## Pleasanter の設定生成のテスト

Node.js 24 があればローカルで実行できます。テストに使う JSON はテスト内で定義しており、Docker イメージやデータベースの準備は不要です。GitHub Actions の Runtime Checks でも同じコマンドを実行します。

```bash
node --test tests/pleasanter-parameters.test.mjs
```

Compose の構成検証は Docker Compose CLI を使います。テスト用の差分からマウント定義を生成して検証します。

```bash
node --test tests/pleasanter-parameters-compose.test.mjs
```
