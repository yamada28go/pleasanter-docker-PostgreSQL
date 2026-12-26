#!/bin/bash

# cron による PostgreSQL メンテナンスの結合テスト
# COMPOSE_PROJECT_NAME に検証専用プロジェクト名を指定し、起動済みの PostgreSQL を使う。
# バックアップ用の共有ロック保持中はメンテナンスが開始されず、解放後に cron から実行されることを確認する。
# テストテーブルの統計とインデックスを調べ、VACUUM・ANALYZE・REINDEX の実行を確かめる。

set -euo pipefail

: "${COMPOSE_PROJECT_NAME:?Set COMPOSE_PROJECT_NAME to a dedicated test project}"

sql() {
	docker compose exec -T postgres-db sh -ec '
		export PGPASSWORD="$POSTGRES_PASSWORD"
		exec psql -X -w -qAt -v ON_ERROR_STOP=1 -h 127.0.0.1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" "$@"
	' sh "$@"
}

sql -c "CREATE TABLE public.ci_maintenance (id int PRIMARY KEY) WITH (autovacuum_enabled = false);
INSERT INTO public.ci_maintenance SELECT generate_series(1, 10);"
index_before=$(sql -c "SELECT pg_relation_filenode('public.ci_maintenance_pkey');")

docker compose up -d --no-deps cron-backup
docker compose exec -T cron-backup bash -se <<'CRON_TEST'
installed=$(crontab -l)
lock_path=$(awk '$9 == "/var/backup_sh/db_maintenance.sh" && $6 == "flock" {print $8}' <<<"$installed")
if [[ "$lock_path" != /tmp/db_backup.lock ]]; then
	printf 'The installed maintenance job must use the shared backup lock\n' >&2
	exit 1
fi
awk -v lock="$lock_path" '
	/^[[:space:]]*($|#)/ {next}
	$6 != "flock" || $8 != lock {exit 1}
	END {if (NR == 0) exit 1}
' <<<"$installed"

wait_for_status() {
	local expected="$1" deadline=$((SECONDS + 100))
	while ((SECONDS < deadline)); do
		if [[ -s /tmp/ci-maintenance.status ]]; then
			if [[ $(</tmp/ci-maintenance.status) == "$expected" ]]; then
				return 0
			fi
			break
		fi
		sleep 1
	done
	printf 'Cron did not produce maintenance status %s\n' "$expected" >&2
	cat /tmp/ci-maintenance.status /tmp/ci-maintenance.log >&2 || true
	return 1
}

exec 9>"$lock_path"
flock --timeout=90 9
echo '* * * * * flock --timeout=2 --conflict-exit-code=75 /tmp/db_backup.lock /var/backup_sh/db_maintenance.sh >>/tmp/ci-maintenance.log 2>&1; echo $? >/tmp/ci-maintenance.status' | crontab -

wait_for_status 75
[[ ! -s /tmp/ci-maintenance.log ]]
printf 'PASS cron started a job and the backup lock blocked maintenance\n'

rm -f /tmp/ci-maintenance.status
flock -u 9
wait_for_status 0
printf '%s\n' "$installed" | crontab -
CRON_TEST

stats=$(sql -c "SELECT last_vacuum IS NOT NULL AND last_analyze IS NOT NULL
FROM pg_stat_user_tables WHERE relid = 'public.ci_maintenance'::regclass;")
index_after=$(sql -c "SELECT pg_relation_filenode('public.ci_maintenance_pkey');")
if [[ "$stats" != t || -z "$index_before" || -z "$index_after" || "$index_before" == "$index_after" ]]; then
	printf 'Cron did not vacuum, analyze, and rebuild the test index\n' >&2
	exit 1
fi
printf 'PASS cron ran VACUUM, ANALYZE, and REINDEX after the lock was released\n'
