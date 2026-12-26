#!/bin/bash

# 起動・復元テストの前に PostgreSQL イメージを取得する。
# CI でレジストリが一時的に失敗しても回復できるよう、取得だけを再試行する。

set -euo pipefail

for attempt in 1 2 3; do
	status=0
	docker compose pull --policy missing postgres-db || status=$?
	if ((status == 0 || attempt == 3)); then
		exit "$status"
	fi

	delay=$((attempt * 5))
	printf 'PostgreSQL image pull failed (attempt %d/3). Retrying in %d seconds.\n' "$attempt" "$delay" >&2
	sleep "$delay"
done
