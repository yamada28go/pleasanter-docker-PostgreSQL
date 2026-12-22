# GitHub Actions によるコンポーネントの脆弱性監視

## 目的

このリポジトリの標準構成で使うコンテナイメージについて、既知の脆弱性を定期的に確認する。コードに変更がない週も、上流イメージの差し替えや脆弱性データベースの更新を反映する。検出時は、対象サービス、バージョン、修正版の有無を特定し、更新作業につなげる。

既存の[動作検査](../../../../.github/workflows/runtime-checks.yml)と独立した[監視ワークフロー](../../../../.github/workflows/security-monitoring.yml)で Trivy のイメージスキャンを行い、公式のセキュリティ告知は週次レビューで確認する。

## 監視対象

コミット `1f93c1a` の [標準設定](../../../../.env)を基準とする。イメージ名とビルド引数は、ワークフローの実行時に Compose から取得する。

| 対象              | 確認した構成                                                                                                           | 監視方法                                                                                                                                                                           |
| ----------------- | ---------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| PostgreSQL        | `postgres:18-alpine`                                                                                                   | イメージ内の Alpine パッケージをスキャンし、PostgreSQL 本体の実バージョンを公式告知と照合する。                                                                                    |
| Pleasanter        | `implem/pleasanter:latest`                                                                                             | OS と検出できる .NET 依存をスキャンし、製品の実バージョンを公式告知と照合する。                                                                                                    |
| CodeDefiner       | `implem/pleasanter:codedefiner`、`extra` プロファイル                                                                  | Pleasanter 本体とは別のイメージとしてスキャンし、実バージョンを確認する。製品の告知で対象範囲を確認する。                                                                          |
| cron-backup       | Debian `trixie-slim`、PGDG の PostgreSQL クライアント、ソースからビルドする `pg_rman` `V1.3.19`、ZIP 配布の AWS CLI v2 | [Dockerfile](../../../../images/cron-backup/Dockerfile) から最終イメージをビルドしてスキャンする。PGDG パッケージ、`pg_rman`、AWS CLI の実バージョンも採取して上流情報と照合する。 |
| HTTPS Portal      | `steveltn/https-portal:1`。Geo 構成でも同じイメージを使用                                                              | HTTPS 追加構成から取得して一度スキャンする。Nginx の実バージョンと配布元の修正状況を確認する。                                                                                     |
| 開発・CI 用の依存 | `devtools`、`package-lock.json`、既存の GitHub Actions                                                                 | 第3段階で `devtools` の最終イメージと npm ロックファイルをスキャンし、Actions は Dependabot の更新 PR で追跡する。                                                                 |

Trivy が参照できるのは、検出できた依存と対応する脆弱性情報。ソースからビルドした `pg_rman`、ZIP で入る AWS CLI、第三者の APT リポジトリである PGDG のパッケージ、Pleasanter 自体の製品固有の告知は、イメージスキャンの結果だけでは網羅できない。初回にイメージから取得できるバージョン情報と SBOM の収録範囲を確認し、取得できなかった項目は結果に明記する。[Trivy の検出範囲](https://trivy.dev/docs/latest/guide/scanner/vulnerability/)、[.NET の検出条件](https://trivy.dev/docs/latest/coverage/language/dotnet/)

- Pleasanter と CodeDefiner は、取得した製品バージョンに対してベンダー告知の影響範囲を確認する。[Pleasanter の告知例](https://pleasanter.org/news/vulnerability-update-20261117)、[Pleasanter のリリース](https://github.com/Implem/Implem.Pleasanter/releases)
- PostgreSQL 本体と PGDG のクライアントは、それぞれのバージョンとベンダーの修正情報を照合する。[PostgreSQL のセキュリティ情報](https://www.postgresql.org/support/security/)
- `pg_rman` は取得タグとビルド元コミットを記録し、AWS CLI はビルド時の `aws --version` に相当する値を記録する。週次レビューで上流の修正情報と照合する。[pg_rman のリリース](https://github.com/ossc-db/pg_rman/releases)、[AWS CLI v2 の変更履歴](https://github.com/aws/aws-cli/blob/v2/CHANGELOG.rst)、[AWS セキュリティ公告](https://aws.amazon.com/security/security-bulletins/)
- HTTPS Portal は上流の更新内容と、同梱する Nginx の修正状況を確認する。[HTTPS Portal のリリース](https://github.com/SteveLTN/https-portal/releases)、[Nginx のセキュリティ情報](https://nginx.org/en/security_advisories.html)

公式情報は初期段階では担当者が週次で確認する。自動照合は、機械可読な情報源があり、取得したバージョンとの対応を検証できるものから追加する。

## 方式の比較

| 方式          | このリポジトリでの使い方                                                                                                                                                                                                                                                                                                               |
| ------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Trivy         | 第1候補。取得済みイメージとローカルビルドを同じ CLI で検査し、JSON の検出結果と CycloneDX 形式の SBOM を保存できる。[イメージのスキャン](https://trivy.dev/docs/latest/target/container_image/)、[SBOM 出力](https://trivy.dev/docs/latest/guide/supply-chain/sbom/)                                                                   |
| Syft と Grype | SBOM を別の用途にも使い、保存した SBOM の再スキャンを中心に運用する場合の候補。2つのツールの更新管理が必要になる。[Syft](https://github.com/anchore/syft)、[Grype](https://github.com/anchore/grype)                                                                                                                                   |
| Docker Scout  | ビルド済みイメージをレジストリで管理し、継続的な再評価をサービス側に任せる場合の候補。[Docker Scout のイメージ分析](https://docs.docker.com/scout/explore/analysis/)                                                                                                                                                                   |
| Dependabot    | GitHub Actions や npm、Dockerfile、Compose の対応する依存について更新 PR を作る補助。`.env` 経由のタグ、可変タグの中身、Dockerfile 内の直接ダウンロードは更新提案の対象になるか個別に確認する。[Dependabot の対応範囲](https://docs.github.com/en/code-security/reference/supply-chain-security/supported-ecosystems-and-repositories) |

## ワークフロー案

1. `schedule` は週1回、毎週月曜 09:23 JST（`23 0 * * 1`、UTC）とし、初回確認や緊急時向けに `workflow_dispatch` も設定する。同時実行数とジョブのタイムアウトに上限を設ける。定期実行はデフォルトブランチへのマージ後に確認する。GitHub の混雑時には実行が遅延または欠落し、公開リポジトリでは60日間活動がないと定期実行が無効になることがある。[GitHub Actions の定期実行](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#schedule)
2. GitHub ホストランナーで `.env.secrets.example` を検証用の `.env.secrets` にコピーし、基本、HTTPS、HTTPS と Geo の3構成を `--profile extra config --no-env-resolution --format json` で展開する。`services` からイメージ参照とビルド情報だけを抽出する。構成間で重複する参照はアーキテクチャごとにまとめ、追加されたサービスの検査漏れを確認できる一覧を出す。[Compose config](https://docs.docker.com/reference/cli/docker/compose/config/)、[Compose のプロファイル](https://docs.docker.com/compose/how-tos/profiles/)
3. 既存の動作検査に合わせ、`linux/amd64` と `linux/arm64` をネイティブランナーで検査する。外部イメージは実行時に pull し、タグと対象アーキテクチャのマニフェスト digest を記録する。`cron-backup` は Compose のビルド引数を使い、`docker compose build --pull --no-cache cron-backup` で再ビルドする。ビルド済みのローカルイメージはイメージ ID を記録し、その実体をスキャンする。配布されていないアーキテクチャがあれば、対象と理由を記録し、運用で必要なら未検査として扱う。
4. Trivy に最新の利用可能な脆弱性 DB を取り込ませ、更新結果を確認する。DB の更新日時、スキャン時刻、チェックアウトしたコミット、Trivy のバージョンを記録する。`trivy image --scanners vuln --format json` で重大度を絞らず検出結果を保存し、同じイメージから CycloneDX SBOM も生成する。実行中のコンテナ、実 DB、AWS 認証情報を使う手順は不要。
5. スキャンジョブの `GITHUB_TOKEN` は `contents: read` から始める。Action は配布元で確認した完全なコミット SHA に固定する。Trivy は既知の改ざん対象リリースを避け、公式アドバイザリを確認して選んだバージョンの CLI を、配布元の署名と署名元を検証して導入する。Docker Hub の取得制限は短い再試行で扱い、継続する場合は読み取り専用のレジストリ認証を検討する。[GitHub Actions の安全な利用](https://docs.github.com/en/actions/reference/security/secure-use#using-third-party-actions)、[Trivy のサプライチェーンに関する告知](https://github.com/aquasecurity/trivy/security/advisories/GHSA-69fq-xp46-6x23)、[Trivy の署名検証](https://trivy.dev/docs/latest/getting-started/signature-verification/)、[Docker Hub の pull 制限](https://docs.docker.com/docker-hub/usage/pulls/)

可変タグで取得したイメージは、スキャン時点の配布物を表す。本番で既に起動しているコンテナや、ローカルの `.env` 上書きで使う別バージョンまで確認するには、デプロイ時のイメージ digest を別途記録し、同じ digest を監視対象に加える。自作イメージも、将来 CI のビルド成果物を配備する場合は、その配布済みイメージを digest で再スキャンできる。

## 結果と通知

- Actions の Job Summary に、検査対象、アーキテクチャ、検査の成否、`CRITICAL`・`HIGH` の件数、修正版の有無、未確認のコンポーネントを出す。CVE/GHSA ID、パッケージ名、検出バージョン、修正バージョン、照合元を詳細で参照できるようにする。JSON、SBOM、バージョン一覧を実行アーティファクトにまとめ、保存期間は30日を初期値とする。Compose の展開結果全体や環境変数は保存対象から外す。[Job Summary](https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-commands#adding-a-job-summary)
- イメージ取得、ビルド、DB 更新、スキャン、必須レポート作成の失敗は検査エラーとして扱う。検査を続けられる対象は処理し、取得済みのレポートを保存した後で失敗を返す。初回は検出内容を要約で確認し、次の段階で未解決の `CRITICAL` と修正版のある `HIGH` をレビュー対象として失敗通知につなげる。修正版のない `HIGH` も結果に残す。
- 初回に、定期実行の通知を受け取る担当者と Actions の通知設定を確認する。担当者は週次で実行時刻、全対象の完了、公式告知を確認する。最後に全対象を検査できた実行が8日以上前なら、スケジュールの状態を調べて必要に応じて再有効化し、手動実行する。[ワークフロー実行の通知](https://docs.github.com/en/actions/concepts/workflows-and-actions/notifications-for-workflow-runs)
- 検出の対応記録にはサービス、アーキテクチャ、パッケージと CVE/GHSA ID、影響、修正候補を残し、同一の指摘は既存の記録を更新する。例外には対象、理由、担当、期限を記録する。更新 PR は対象イメージを再スキャンし、PostgreSQL、Pleasanter、CodeDefiner、`pg_rman` に関わる更新は既存の起動・復元検査も確認する。
- 継続的にアラートを管理したくなった段階で、利用可能なリポジトリなら SARIF を Code scanning に送る。サービスとアーキテクチャごとにカテゴリを固定し、アップロードするジョブだけに `security-events: write` を付ける。公開リポジトリでは利用でき、条件を満たす非公開リポジトリでは GitHub Code Security の有効化が必要。[GitHub の SARIF アップロード](https://docs.github.com/en/code-security/how-tos/find-and-fix-code-vulnerabilities/integrate-with-existing-tools/upload-sarif-file)

## 実施計画

### 1. 監視の導入 PR

1. `scripts/security-monitoring.sh` を追加し、Compose の3構成を展開して検査対象を抽出する。サービス名、構成名、イメージ参照またはビルド情報を記録する。同じイメージ参照はアーキテクチャごとに一度取得し、対応する全サービスを一覧に残す。初回の想定は外部イメージ4種と `cron-backup` の計5種で、`devtools` は第3段階の対象として一覧に記載する。新しいサービスが追加された場合も一覧に現れることを確認する。
2. `ubuntu-latest` と `ubuntu-24.04-arm` で取得処理を実装する。外部イメージはタグを対象アーキテクチャのマニフェスト digest に解決し、その digest で pull してローカルの実体を検査する。マルチアーキテクチャの一覧と単一マニフェストの両方を扱う。初期の必須対象は5サービス × 2アーキテクチャとする。配布元のマニフェストで対象アーキテクチャの提供がないことを確認できた場合は根拠を記録し、担当者が運用の対象範囲を確認する。タイムアウトや取得制限は検査エラーとして扱う。[Docker Buildx のイメージ情報](https://docs.docker.com/reference/cli/docker/buildx/imagetools/inspect/)
3. `cron-backup` を再ビルドし、Compose が使用したビルド引数とローカルイメージ ID を取得する。PGDG クライアントのパッケージ版と AWS CLI の実バージョンを採取する。`pg_rman` はチェックアウト直後の `git rev-parse HEAD` をビルド中に取得し、最終イメージから読める方法で記録する。外部イメージの製品バージョンはイメージのメタデータやファイルから採取し、取得できない項目は要確認として公式情報の週次確認に渡す。
4. `.github/workflows/security-monitoring.yml` を追加する。署名を検証した Trivy を固定バージョンで導入し、両ランナーでスキャン前に `trivy image --download-db-only` を実行する。取得したイメージから JSON と CycloneDX SBOM を作成する。Trivy のイメージ検査と SBOM 生成には各10分、ジョブ全体には35分の上限を設定し、初回の実測後に見直す。対象ごとの判定は処理を継続できる形で記録し、Job Summary とアーティファクトを出力してから最終結果を確定する。[Trivy の DB 更新](https://trivy.dev/docs/latest/guide/configuration/db/)
5. `tests/security-monitoring.sh` を追加する。固定した Compose・Trivy の JSON とコマンドの代替実装で、対象抽出、重大度判定、失敗時のレポート保存を検証する。既存の [Runtime Checks](../../../../.github/workflows/runtime-checks.yml) の軽量ジョブでテストを実行し、新規シェルを `scripts/lint.sh` と `scripts/format.sh` の対象に加える。PR 上では固定データの検証を行い、実イメージの定期監視は専用ワークフローで実行する。

PR の完了条件は、以下の判定テストと `make lint` が通ること。Docker を使える検証環境では amd64 で実イメージの取得・ビルド・スキャンを一巡させ、未確認のアーキテクチャと製品バージョンの取得状況を PR に記録する。

| 検証ケース                                                   | 期待結果                                                                                                                                      |
| ------------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------- |
| 基本・HTTPS・Geo を展開する                                  | `codedefiner` が含まれる。HTTPS・Geo で共通のイメージは1回スキャンし、両構成から参照されることを表示する。                                    |
| イメージのタグがスキャン中に更新される                       | 記録済みの digest を使って JSON と SBOM を作成する。                                                                                          |
| 指摘なし、修正版あり・なしの `HIGH`、修正版なしの `CRITICAL` | 初回は重大度と修正版の有無を表示する。第2段階では有効な例外を除き、`CRITICAL` は修正版の有無を問わず、`HIGH` は修正版がある場合に失敗とする。 |
| 一部の pull またはビルドに失敗する                           | 失敗した対象と理由を表示し、残りの対象を検査して結果を保存する。最終判定は失敗になる。                                                        |
| DB 更新に失敗する、または必要な JSON が欠落・破損する        | 検査エラーとして記録し、最終判定は失敗になる。                                                                                                |
| 配布元が対象アーキテクチャを提供していない                   | 対象と根拠を表示する。運用で必要な組み合わせなら未検査として失敗にする。                                                                      |

### 2. 初回稼働の確認と重大度判定の有効化

1. 導入 PR をデフォルトブランチにマージし、Actions の画面から手動実行する。amd64 と arm64 の両方で5サービスの処理状況を確認し、検査できた対象の digest または ID、DB 更新日時、JSON、SBOM、バージョン一覧を照合する。取得できなかったバージョンは対象ごとの確認手順と担当を記録する。[GitHub Actions の手動実行](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow)
2. 月曜 09:23 JST の定期実行を確認する。手動実行と定期実行の URL、対象コミット、所要時間、未検査の理由、担当者の Actions 通知設定をこのメモに記録する。検査エラーや未検査があれば再実行し、最初の完全な実行で検出内容をレビューする。
3. レビュー後、`CRITICAL` と修正版のある `HIGH` の失敗判定を別 PR で有効にする。例外が必要な場合はサービス、アーキテクチャ、パッケージ、CVE/GHSA ID、理由、担当、期限を記録する。有効な例外も要約に表示し、期限切れは再び判定対象にする。担当者が失敗通知から該当の要約を開けることまで確認する。

定期運用の完了条件は、両アーキテクチャで必要な対象を検査でき、担当者が結果と失敗通知を確認できること。担当者は週次で最終完了時刻と公式告知を確認し、更新が必要な場合は対象イメージの再スキャンと既存の起動・復元検査を更新 PR で確認する。

### 3. 開発・CI 用の依存へ拡張

- 定期運用の開始後に、`devtools` の最終イメージと `package-lock.json` のスキャンを追加する。開発用の結果は要約に明示し、初回レビューを経て失敗条件を決める。
- `.github/dependabot.yml` を追加し、まず `github-actions` と `npm` の週次更新を設定する。Dockerfile と Compose は現行のタグや変数を認識できるか確認してから追加する。Code scanning で履歴を管理する場合は SARIF を追加する。

## 調査結果と未確認事項

2026-12-20 に、サンプルの `.env.secrets` を用意した検証用コピーで、Docker Compose v5.6.1 による3構成の展開を確認した。基本構成では `extra` を含めて5サービス、HTTPS 構成と Geo 追加構成では各6サービスだった。外部イメージ参照と、`cron-backup` の `POSTGRES_VERSION=18`、`PG_RMAN_VERSION=V1.3.19` を取得できた。

ローカル環境に `make` がないため、今回追加した Markdown は Prettier と markdownlint-cli2 を直接実行して検証した。

2026-12-21 に第1段階の[監視ワークフロー](../../../../.github/workflows/security-monitoring.yml)、[スキャンスクリプト](../../../../scripts/security-monitoring.sh)、[回帰テスト](../../../../tests/security-monitoring.sh)を追加した。初回は脆弱性の件数を報告し、取得・ビルド・DB 更新・レポート作成のエラーや必須プラットフォームの未提供を失敗として扱う。`devtools` は一覧で `deferred` と表示する。

アーティファクトには `run.json`、`targets.json`、`summary.md` と、対象ごとの `result.json`、脆弱性 JSON、CycloneDX SBOM が入る。イメージ設定は脆弱性 JSON から取り除く。`cron-backup` はビルド中に記録した `pg_rman` のコミット、PGDG クライアントのパッケージ版、AWS CLI のバージョンを読み取る。外部イメージは取得できたメタデータと SBOM からバージョンを採取し、欠落した項目を `review required` と表示する。

検証用コピーの `devtools` で `bash scripts/lint.sh`、`bash tests/security-monitoring.sh`、`bash tests/backup-scripts.sh` と、追加・変更したワークフローの `actionlint` が通過した。固定データでは、構成の重複排除、digest での対象固定、検出件数、取得・ビルド・DB 更新・レポートの異常時の判定、単一マニフェストのプラットフォーム判定を確認した。

実イメージの検証で、Pleasanter と CodeDefiner の OCI バージョンラベルにベース OS のバージョンが入ることを確認した。修正後は SBOM の製品パッケージを優先し、OCI ラベルは配布元が確認できた場合に使う。検証で取得した両製品の SBOM とイメージを使い、いずれも製品バージョン `1.5.11.0` を取得できることを再確認した。

検証専用の Docker 環境で `bash scripts/security-monitoring.sh linux/amd64 <レポートディレクトリ>` を実行し、`cron-backup` の再ビルド、JSON と SBOM の生成、`pg_rman`・PGDG クライアント・AWS CLI の情報取得を確認した。初回の HTTPS Portal は Java DB の取得に時間がかかり、Trivy の既定5分の制限に達した。他の4対象の結果は保存できた。この結果を受けて Trivy のイメージ処理の上限を10分に延長した。

取得済みの DB で amd64 の外部イメージ4種を再検査し、すべての JSON と SBOM を生成できた。HTTPS Portal の Nginx は `1.31.9-1~trixie` と確認でき、HTTPS Portal 自体のバージョンは `review required` と表示された。

デフォルトブランチへのマージ後に、amd64 と arm64 の手動実行でキャッシュがない状態からの検査を確認する。続けて月曜の定期実行を確認し、第2段階のレビューと通知確認に進む。

## Compose デプロイ時の検査

2026-12-22 に `bash scripts/security-monitoring.sh deploy [base|https|geo] [--migrate]` を追加した。配備先 Docker Engine のアーキテクチャを用い、選んだ Compose 構成の外部イメージを digest で取得する。自作イメージは一意の候補タグでビルドしてイメージ ID を検査する。`--migrate` を指定した場合は `codedefiner` も検査対象に加える。

検査エラー、`CRITICAL`、修正版のある `HIGH` があれば、起動とマイグレーションの前に停止する。合格した場合は実行ごとの `.ai-work/deploy-*/compose.scanned.yml` に配備用の参照を固定し、Compose の展開結果が一致することを確かめてから起動する。起動とマイグレーションの間は `flock` で同じチェックアウトからの同時配備を防ぐ。`--migrate` がある場合は PostgreSQL の起動とヘルスチェックを待って CodeDefiner を実行し、成功後に残りのサービスを起動する。レポートと配備用の上書きファイルは同じディレクトリに残す。

ホストに `make` がないため、検証用 `devtools` で `bash scripts/lint.sh` を直接実行した。セキュリティ監視と既存のバックアップの回帰テスト、`actionlint` も通過した。回帰テストでは重大度、DB 更新失敗、Compose のイメージ不一致、配備ロック中に起動しないことと、マイグレーション失敗時にアプリの起動を止めることを確認した。検証専用の Compose プロジェクトでは、固定したローカルイメージ ID で `up` と `run` が動作した。本番の DB とサービスの起動は検証の対象外とした。
