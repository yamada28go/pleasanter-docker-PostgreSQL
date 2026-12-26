#!/bin/bash

# pg_dumpall で作成した論理バックアップの復元テスト
# pleasanter-smoke.sh の実行後、同じ検証専用プロジェクト名を COMPOSE_PROJECT_NAME に指定する。
# tests/compose.restore.yml の postgres-restore に 7z アーカイブから復元し、検証行を照合する。
# 認証に失敗した場合は、バックアップがエラーになり完成ファイルを公開しないことも確認する。

set -euo pipefail

: "${COMPOSE_PROJECT_NAME:?Set COMPOSE_PROJECT_NAME to a dedicated smoke-test project}"

run_backup() {
	docker compose run --rm --no-deps -T -e ENABLE_S3_BACKUP=0 "$@" cron-backup /var/backup_sh/pg_dumpall.sh
}

run_backup
docker compose up --wait --wait-timeout 90 postgres-restore

docker compose run --rm --no-deps -T cron-backup bash -eo pipefail -c '
	shopt -s nullglob
	archives=(/var/db_backup/dumpall/*/*.sql.7z)
	if ((${#archives[@]} != 1)); then
		printf "Expected one pg_dumpall archive, found %s\n" "${#archives[@]}" >&2
		exit 1
	fi

	restore_sql() {
		PGPASSWORD="$POSTGRES_PASSWORD" psql -X -w -qAt -v ON_ERROR_STOP=1 \
			-h postgres-restore -U postgres "$@"
	}

	# The target already has the bootstrap role. Preserve its ALTER ROLE and grants.
	7z x -so "-p$ZIP_PASSWORD" "${archives[0]}" |
		sed "0,/^CREATE ROLE postgres;\$/ { /^CREATE ROLE postgres;\$/d; }" |
		restore_sql -d postgres >/dev/null
	restored=$(restore_sql -d Implem.Pleasanter -c "SELECT marker FROM public.ci_volume_probe;")
	if [[ "$restored" != volume-persistence-ok ]]; then
		printf "Restored probe row differs from the source\n" >&2
		exit 1
	fi
	printf "PASS restored the pg_dumpall archive and read the expected row\n"
'

failed_dump_dir=/var/db_backup/ci-failed-dumpall
if output=$(run_backup -e PGPASSWORD=invalid-for-ci -e "DUMPALL_BACKUP_DIR=$failed_dump_dir" 2>&1); then
	printf 'pg_dumpall.sh returned success with the wrong password\n%s\n' "$output" >&2
	exit 1
fi
if [[ "$output" != *"password authentication failed"* ]]; then
	printf 'pg_dumpall.sh failed before reaching the expected authentication check\n%s\n' "$output" >&2
	exit 1
fi
docker compose run --rm --no-deps -T cron-backup sh -ec '
	leftover=$(find "$1" -type f -print)
	if [ -n "$leftover" ]; then
		printf "The failed dump published a file:\n%s\n" "$leftover" >&2
		exit 1
	fi
' sh "$failed_dump_dir"
printf 'PASS pg_dumpall.sh returned nonzero without publishing a file when authentication failed\n'
