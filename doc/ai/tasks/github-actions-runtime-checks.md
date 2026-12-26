# GitHub Actions の動作検査

## 目的

PR 上で、空の環境から PostgreSQL と Pleasanter を起動し、取得したバックアップからテストデータを復元できることを確認する。静的検査は [既存のワークフロー](../../../.github/workflows/lint-and-format.yml) を使う。

## 確認済み

2026-12-20 にコミット `29b3592` の構成を調査した。

- サンプルの `.env.secrets` を使った設定検証で、基本構成、HTTPS 追加構成、HTTPS と Geo の追加構成が `docker compose config --quiet` を通過した。`extra` プロファイルを有効にすると `codedefiner` と `devtools` が展開されることも確認した。
- [S3 同期スクリプト](../../../images/cron-backup/shell/sync_to_s3.sh) を `source` し、AWS 呼び出しを模擬した。`ENABLE_S3_BACKUP` の未設定時と `0` の両方で同期処理に進み、模擬した同期コマンドが終了コード `23` を返しても、スクリプトの終了コードは `0` だった。
- [論理バックアップスクリプト](../../../images/cron-backup/shell/pg_dumpall.sh) は `pg_dumpall` の出力を `7z` に渡す。コードの確認では、ダンプ側が失敗しても後続処理に進む経路がある。
- コミット済みの [Geo IP リスト](../../../images/steveltn/https-portal/jp.nginx-geo.txt) はコメントのみで、[Geo 設定](../../../docker-compose.https-portal.geo.yml) が参照する `$ipv4_jp` を定義していない。Compose の設定検証は Nginx 設定の有効性まで確認しない。

## 未確認

調査時の環境では Docker Engine への接続権限がなく、コンテナの起動、バックアップの生成・復元、PITR、HTTPS の実動作は未検証。

## ステップ1の実装

2026-12-20 に [動作検査ワークフロー](../../../.github/workflows/runtime-checks.yml) を追加した。ブランチへの push と PR で実行する。Compose の3構成を `config --quiet` で検証し、`bash tests/backup-scripts.sh` で AWS CLI、ロック、DB ダンプ、圧縮を代替コマンドで検査する。実 DB や外部サービスは使用しない。

- S3 同期を `ENABLE_S3_BACKUP=1` の場合だけ実行し、AWS CLI の失敗を呼び出し元へ返す。
- ダンプと圧縮がともに成功した場合だけバックアップを配置する。同期の失敗は非ゼロで終了し、完成済みのバックアップは残す。
- 手元で Compose の3構成とシェルの回帰テストを実行した。検証用コピーで S3 の判定と `pipefail` をそれぞれ無効にし、該当するテストが失敗することを確認した。GitHub Actions 上での実行は変更の push 後に確認する。

## ステップ2の実装

ワークフローに `Pleasanter Startup and Data Persistence` ジョブを追加した。[起動検査](../../../tests/pleasanter-smoke.sh) は、`cron-backup` をビルドし、空のボリュームから PostgreSQL と CodeDefiner を起動する。`cron-backup` の PostgreSQL クライアントを使って認証付きで Pleasanter の `Users` テーブルを読み、Pleasanter のログイン画面が HTTP 200 とパスワード入力欄を返すことを確認する。

PostgreSQL のコンテナ ID が再作成で変わり、同じテスト行を再取得できることを合格条件にする。再作成後はログイン画面も再確認する。実行ごとに固有の Compose プロジェクトを使い、失敗時はサービスログを出力し、終了時に検証用リソースを片付ける。イメージやビルド依存の取得には外部通信が発生する。

ローカルの Docker Desktop で、Linux コンテナを使った一連の検査が通過した。ポート競合を避けるため、ローカル試験では DB ポートの公開を解除し、Web ポートを動的に割り当てた。PostgreSQL 18 と CodeDefiner 1.5.11.0 で、初期化済み DB の読み取り、再作成前後のログイン画面、テスト行の保持を確認した。GitHub Actions 上のステップ2の実行結果は未確認。

## ステップ3の実装

[論理復元の検査](../../../tests/pg-dumpall-restore.sh) を起動検査の後に追加した。ステップ2で書き込んだテスト行を含む検証用 DB に対して、通常の `pg_dumpall.sh` を実行する。スクリプトはテスト用の `ZIP_PASSWORD` で `.sql.7z` を作成し、検証用のバックアップボリュームに保存する。

生成したファイルを `7z x -so` で展開し、別の空の PostgreSQL に `psql -v ON_ERROR_STOP=1` で流す。復元先も `postgres` を初期管理者にし、ダンプの先頭にある `CREATE ROLE postgres;` の重複を避ける。`ALTER ROLE` とロール付与は適用する。復元先でテスト行を照合し、別途、誤った DB パスワードで実行したダンプが非ゼロで終了してファイルを公開しないことも確認する。

ローカルの Docker Desktop で、PostgreSQL 18 を使った生成・復元とテスト行の照合が通過した。不正なパスワードを最初のダンプに渡した別の実行では、復元検査全体が終了コード `1` になることも確認した。GitHub Actions 上のステップ3の実行結果は未確認。

## ステップ4の実装

[PITR ワークフロー](../../../.github/workflows/pitr-check.yml) を追加した。ブランチへの push と手動実行で、検証専用の Compose プロジェクトを使う。

[PITR 検査](../../../tests/pitr.sh) は、フルと差分のバックアップがカタログ上で `OK` であることと、指定時刻後のトランザクションを含む WAL が保存されたことを確認する。復旧が指定時刻で一時停止した状態で行を比較し、昇格後に書き込みを検証する。[復元手順](../../pitr-restore.md)

ローカルの Docker Desktop で PostgreSQL 18 と pg_rman V1.3.19 を使い、フル・差分の適用、WAL 保存、指定時刻での行の比較、昇格後の書き込みまで通過した。GitHub Actions 上の実行結果は未確認。

## ステップ5の実装

[cron と DB メンテナンスの検査](../../../tests/cron-maintenance.sh) を動作検査に追加した。検証用コンテナでメンテナンスを毎分に設定し、バックアップ用ロックを保持している間に cron が起動したコマンドが排他で止まることを確認する。解放後の実行は、テストテーブルの VACUUM・ANALYZE の実績とインデックスの再構築を PostgreSQL で確認する。

起動・論理復元・cron のジョブと PITR のジョブは、既存の x64 ランナーに加え、`ubuntu-24.04-arm` でも実行する。

手元の x64 Docker Engine で cron の起動、ロック保持中の排他、ロック解放後の VACUUM・ANALYZE・REINDEX を確認した。arm64 ランナーの実行結果は未確認。

## 実装順

1. PR 用ジョブで Compose の3構成を検証する。シェルの回帰テストでは、S3 無効時に AWS 呼び出しが発生せず、同期やダンプの失敗が非ゼロ終了になることを確認する。再現済みの不具合はテストと合わせて修正する。
2. Ubuntu ランナーで `cron-backup` をビルドし、空のボリュームから PostgreSQL、CodeDefiner、Pleasanter の順に起動する。認証付き SQL とログイン画面の応答を確認し、DB コンテナの再作成後もテスト行が残ることを確認する。
3. `pg_dumpall.sh` の `.7z` を展開し、別の空の PostgreSQL インスタンスへ `psql -v ON_ERROR_STOP=1` で復元する。テスト行の値を照合し、意図的にダンプを失敗させた場合は検査が落ちることも確認する。
4. ブランチへの push と手動実行で起動するジョブに `pg_rman` のフル・差分バックアップ、WAL 保存、指定時刻への復元を追加する。復元時刻より前の行があり、後の行がなく、昇格後に書き込めることを合格条件にする。[PITR 復元手順](../../pitr-restore.md)
5. 必要に応じて cron の起動と排他、DB メンテナンス、arm64、ローカル HTTPS と Geo、S3 互換サービスへの同期を追加する。公開 DNS、実際の証明書発行・更新、実 AWS の権限は専用の検証環境で扱う。

PR ジョブにはサンプルの認証情報と実行ごとに固有の Compose プロジェクトを使う。起動待ちに上限を設け、失敗時は `docker compose ps` とサービスログを採取する。検証で作成したコンテナとボリュームは終了時に片付ける。

## PostgreSQL イメージ取得の再試行

2026-12-26 に、PR #44 の Pleasanter 起動検査で PostgreSQL イメージのレイヤー取得が Docker Hub の `502 Bad Gateway` で失敗した。起動検査と PITR の準備で共通の PostgreSQL イメージを事前に取得し、取得失敗時にだけ再試行する。取得成功後は既存のテストを通常どおり実行し、上限まで取得できなければ準備ステップを失敗させる。

取得成功、一時的な失敗からの回復、上限に達した場合の終了コードを代替コマンドで検証する。起動検査と論理復元が同じイメージタグを使うことも Compose の構成で確認する。

[取得スクリプト](../../../tests/pull-postgres-image.sh) を両方のワークフローの準備ステップに追加した。`docker compose pull --policy missing postgres-db` を最大 3 回実行し、失敗後は 5 秒、10 秒の順に待つ。

- `bash -n tests/pull-postgres-image.sh` が通過した。`bash .ai-work/verify-postgres-pull.sh` で `docker` と `sleep` を代替し、初回成功、2 回目と 3 回目での回復、3 回失敗したときの終了コード保持を確認した。
- `docker compose config --no-env-resolution --format json` で、起動・論理復元・PITR が `postgres:18-alpine` を使うことを確認した。事前取得したイメージは起動用と復元用の両方で使われる。
- サンプルの `.env.secrets` を使う検証専用プロジェクトで、`bash tests/pull-postgres-image.sh`、`bash tests/pleasanter-smoke.sh`、`bash tests/pg-dumpall-restore.sh` を順に実行した。ローカルにあるイメージが再利用され、ログイン画面、DB 再作成後のデータ保持、復元先の照合まで通過した。修正後の GitHub Actions での実行は未確認。
