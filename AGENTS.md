# AGENTS.md

## リポジトリの構成

- [docker-compose.yml](docker-compose.yml) は PostgreSQL、Pleasanter、CodeDefiner、バックアップの基本構成です。
- [readme.md](readme.md) に初期化と起動の順序、[doc/development.md](doc/development.md) に開発コマンドがあります。HTTPS と復元の手順は [README の詳細ドキュメント一覧](readme.md#詳細ドキュメント) から参照できます。

## 検証

- 静的検査は `make lint` を使います。整形が必要な場合は `make format` を実行し、差分を確認します。どちらも Docker Compose の `devtools` を使用します。
- 検証用の新規チェックアウトでは `.env.secrets.example` から `.env.secrets` を用意できます。既存の `.env.secrets` は上書きせず、秘密値をログや共有メモに転記しないでください。
- DB の初期化、復元、ボリューム削除を伴う検証は、検証専用の Compose プロジェクトとデータで実行します。実行できなかった検証は、その理由とともに記録します。

## 作業の引き継ぎ

- 別セッションで再開する調査や実装には、[doc/ai/tasks/](doc/ai/tasks/) の該当タスクの `README.md` を参照します。必要に応じてタスクごとにフォルダを作り、`README.md` に目的、決定と理由、検証結果、未確認事項、次の作業を記録します。
- AI との対話を保存する場合は、`.ai-work/conversations/<チケットIDまたはタスク名>/YYYY-MM-DD.md` に日付ごとに残します。GitHub Issue がある場合は `issue-123` の形式を使い、番号がまだない場合は `doc/ai/tasks/` のタスクフォルダ名を使います。
- 生ログや一時ファイルは Git の追跡対象外の `.ai-work/` に置きます。共有メモには再現に必要なコマンドや結果の要点を記載します。
