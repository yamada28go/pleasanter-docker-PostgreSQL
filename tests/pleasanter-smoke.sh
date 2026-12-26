#!/bin/bash

# Pleasanter の初期化と PostgreSQL のデータ保持を確認するスモークテスト
# 空のボリュームを使う検証専用プロジェクト名を COMPOSE_PROJECT_NAME に指定する。
# CodeDefiner で DB を初期化し、認証付き SQL と Web のログイン画面の応答を確認する。
# DB コンテナを再作成した後も検証行が残り、ログイン画面が応答することを確かめる。

set -euo pipefail

: "${COMPOSE_PROJECT_NAME:?Set COMPOSE_PROJECT_NAME to a dedicated smoke-test project}"

APP_DB='Implem.Pleasanter'

run_sql() {
	docker compose run --rm --no-deps -T cron-backup sh -ec '
		export PGPASSWORD="$POSTGRES_PASSWORD"
		exec psql -X -w -qAt -v ON_ERROR_STOP=1 \
			-h "$BACKUP_DB_HOST" -p "$BACKUP_DB_PORT" -U "$BACKUP_DB_USER" "$@"
	' sh -d "$APP_DB" "$@"
}

wait_for_login_page() {
	local address login_url deadline response http_status=unknown
	address=$(docker compose port pleasanter-web 8080)
	login_url="http://${address}/users/login"
	deadline=$((SECONDS + 120))

	while ((SECONDS < deadline)); do
		if response=$(curl --noproxy '*' --silent --compressed --max-time 5 --write-out $'\n%{http_code}' "$login_url"); then
			http_status=${response##*$'\n'}
			if [[ "$http_status" == 200 ]] &&
				grep -Eiq "<input[^>]*[[:space:]]type[[:space:]]*=[[:space:]]*['\"]?password(['\"[:space:]>])" <<<"$response"; then
				printf 'PASS Pleasanter login form returned HTTP 200\n'
				return 0
			fi
		fi
		sleep 2
	done

	printf 'Pleasanter login form unavailable at %s (last HTTP status: %s)\n' "$login_url" "$http_status" >&2
	return 1
}

docker compose build cron-backup
docker compose up --wait --wait-timeout 150 postgres-db
docker compose run --rm -T codedefiner _rds /y /l ja /z Asia/Tokyo

run_sql -c 'SELECT 1 FROM "Implem.Pleasanter"."Users" LIMIT 0;'
printf 'PASS authenticated SQL can read the initialized Pleasanter database\n'

docker compose up -d --no-deps pleasanter-web
wait_for_login_page

run_sql -c "CREATE TABLE public.ci_volume_probe (marker text PRIMARY KEY);
INSERT INTO public.ci_volume_probe VALUES ('volume-persistence-ok');"

original_db=$(docker compose ps -q postgres-db)
docker compose up --wait --wait-timeout 150 --no-deps --force-recreate postgres-db
recreated_db=$(docker compose ps -q postgres-db)
if [[ -z "$original_db" || -z "$recreated_db" || "$original_db" == "$recreated_db" ]]; then
	printf 'PostgreSQL container was not recreated\n' >&2
	exit 1
fi

persisted=$(run_sql -c 'SELECT marker FROM public.ci_volume_probe;')
if [[ "$persisted" != 'volume-persistence-ok' ]]; then
	printf 'The probe row did not survive PostgreSQL container recreation\n' >&2
	exit 1
fi
printf 'PASS authenticated SQL reads the probe row after PostgreSQL recreation\n'

wait_for_login_page
