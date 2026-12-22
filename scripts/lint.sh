#!/usr/bin/env bash

# make lint から呼ばれ、Compose、Dockerfile、シェル、Markdown、YAML を静的検査する。
# 失敗した検査の終了コードを呼び出し元に返す。

set -euo pipefail

# ファイルの相対パスをリポジトリルートにそろえる。
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

YAML_FILES=(
	docker-compose.yml
	docker-compose.https-portal.yml
)

# 監視用の構成は、導入済みのファイルだけを検査に加える。
OPTIONAL_YAML_FILES=(
	docker-compose.monitoring.yml
	monitoring/prometheus/prometheus.yml
	monitoring/grafana/provisioning/datasources/prometheus.yml
)

require_command() {
	if ! command -v "$1" >/dev/null 2>&1; then
		echo "Required command not found: $1" >&2
		exit 1
	fi
}

# プロジェクトにインストールした Node.js ツールを優先し、次に PATH を調べる。
run_node_tool() {
	local tool="$1"
	shift

	if [[ -x "${ROOT_DIR}/node_modules/.bin/${tool}" ]]; then
		"${ROOT_DIR}/node_modules/.bin/${tool}" "$@"
		return
	fi

	require_command "$tool"
	"$tool" "$@"
}

append_existing_files() {
	local path
	for path in "$@"; do
		if [[ -f "${path}" ]]; then
			YAML_FILES+=("${path}")
		fi
	done
}

require_command docker
require_command hadolint
require_command shellcheck
require_command yamllint

# Compose の設定を展開して検証する。展開後の設定はログに出力しない。
echo "[lint] docker compose config"
docker compose config >/dev/null

if [[ -f docker-compose.monitoring.yml ]]; then
	echo "[lint] docker compose monitoring config"
	docker compose -f docker-compose.yml -f docker-compose.monitoring.yml config >/dev/null
fi

# Dockerfile とシェルスクリプトの問題をリポジトリのルールで検出する。
echo "[lint] hadolint"
hadolint images/cron-backup/Dockerfile

echo "[lint] shellcheck"
shellcheck -x \
	images/cron-backup/shell/common.sh \
	images/cron-backup/shell/db_maintenance.sh \
	images/cron-backup/shell/pg_dumpall.sh \
	images/cron-backup/shell/pg_rman.sh \
	images/cron-backup/shell/pg_rman_env.sh \
	images/cron-backup/shell/sync_to_s3.sh \
	images/cron-backup/shell/syslogs_maintenance/syslogs_maintenance.sh \
	images/postgres-db/docker-entrypoint-wrapper.sh \
	scripts/security-monitoring.sh \
	tests/security-monitoring.sh \
	scripts/lint.sh \
	scripts/format.sh

# Markdown の文書構造と、対象 YAML ファイルの記法をそれぞれ確認する。
echo "[lint] markdownlint"
run_node_tool markdownlint-cli2 \
	readme.md \
	"doc/**/*.md"

echo "[lint] yamllint"
append_existing_files "${OPTIONAL_YAML_FILES[@]}"
yamllint \
	"${YAML_FILES[@]}"

echo "[lint] done"
