#!/bin/bash

# pg_rman による PostgreSQL の指定時点復旧テスト
# 空のボリュームを使う検証専用プロジェクト名を COMPOSE_PROJECT_NAME に指定する。
# フル・増分バックアップと WAL のアーカイブを確認し、指定時刻に復旧する。
# 復旧時刻の前後に書き込んだ行を照合し、復旧完了後に書き込めることを確認する。

set -euo pipefail

: "${COMPOSE_PROJECT_NAME:?Set COMPOSE_PROJECT_NAME to a dedicated PITR test project}"

sql() {
	docker compose exec -T postgres-db sh -ec '
		export PGPASSWORD="$POSTGRES_PASSWORD"
		exec psql -X -w -qAt -v ON_ERROR_STOP=1 -h 127.0.0.1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" "$@"
	' sh "$@"
}

backup_tool() {
	docker compose run --rm --no-deps -T cron-backup bash -ec '
		source /var/backup_sh/pg_rman_env.sh
		"$@"
	' bash "$@"
}

wait_for_sql() {
	local query="$1" expected="$2" deadline=$((SECONDS + 120)) result
	while ((SECONDS < deadline)); do
		if result=$(sql -c "$query" 2>/dev/null) && [[ "$result" == "$expected" ]]; then
			return 0
		fi
		sleep 2
	done
	printf 'Timed out waiting for %s to return %s\n' "$query" "$expected" >&2
	return 1
}

docker compose build cron-backup
docker compose up --wait --wait-timeout 150 postgres-db

sql -c "CREATE TABLE pitr_probe (marker text PRIMARY KEY); INSERT INTO pitr_probe VALUES ('full');"
backup_tool /var/backup_sh/pg_rman.sh FULL
sleep 1
sql -c "INSERT INTO pitr_probe VALUES ('incremental');"
backup_tool /var/backup_sh/pg_rman.sh INCREMENTAL

catalog=$(backup_tool pg_rman show)
printf '%s\n' "$catalog"
grep -Eq '[[:space:]]FULL[[:space:]].*[[:space:]]OK[[:space:]]*$' <<<"$catalog"
grep -Eq '[[:space:]]INCR[[:space:]].*[[:space:]]OK[[:space:]]*$' <<<"$catalog"

sql -c "INSERT INTO pitr_probe VALUES ('before-target');"
# pg_rman takes a second-resolution timestamp. Leave time on both sides of it.
target=$(sql -c "SELECT to_char((clock_timestamp() AT TIME ZONE 'UTC') + interval '2 seconds', 'YYYY-MM-DD HH24:MI:SS');")
sql -c "SELECT pg_sleep(3); INSERT INTO pitr_probe VALUES ('after-target');" >/dev/null
wal_segment=$(sql -c 'SELECT pg_walfile_name(pg_current_wal_insert_lsn());')
[[ "$wal_segment" =~ ^[0-9A-F]{24}$ ]]
sql -c 'SELECT pg_switch_wal();' >/dev/null
docker compose exec -T postgres-db sh -ec '
	archive="${POSTGRES_ARCLOG_PATH:-/var/lib/postgresql/arclog}/$1"
	for attempt in $(seq 1 60); do
		if [ -s "$archive" ] && [ -f "$PGDATA/pg_wal/archive_status/$1.done" ]; then
			exit 0
		fi
		sleep 2
	done
	printf "WAL segment was not archived: %s\n" "$1" >&2
	exit 1
' sh "$wal_segment"
printf 'PASS archived WAL segment %s\n' "$wal_segment"

docker compose stop postgres-db
backup_tool pg_rman restore --recovery-target-time "$target"
docker compose up -d --no-deps postgres-db
wait_for_sql 'SELECT pg_get_wal_replay_pause_state();' paused

expected=$'before-target\nfull\nincremental'
rows=$(sql -c 'SELECT marker FROM pitr_probe ORDER BY marker COLLATE "C";')
if [[ "$rows" != "$expected" ]]; then
	printf 'Unexpected rows at recovery target %s UTC:\n%s\n' "$target" "$rows" >&2
	exit 1
fi
printf 'PASS recovered only the expected rows at %s UTC\n' "$target"

sql -c 'SELECT pg_wal_replay_resume();' >/dev/null
wait_for_sql 'SELECT pg_is_in_recovery();' f
written=$(sql -c "INSERT INTO pitr_probe VALUES ('after-promotion') RETURNING marker;")
[[ "$written" == after-promotion ]]
printf 'PASS wrote a row after promotion\n'
