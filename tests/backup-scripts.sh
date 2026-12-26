#!/bin/bash

# バックアップと S3 同期スクリプトの単体テスト
# AWS CLI、flock、pg_dumpall、7z をテスト用コマンドに置き換えて、Bash で実行する。
# S3 の有効・無効とロック時の挙動、失敗の伝播、完成済みアーカイブの保持を確認する。
# 検証には一時ディレクトリとテストデータを使う。

set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
BACKUP_SHELL="$ROOT_DIR/images/cron-backup/shell"
TEMP_ROOT=$(cd "${TMPDIR:-/tmp}" && pwd -P)
TEST_DIR=$(mktemp -d "$TEMP_ROOT/backup-scripts.XXXXXX")
[[ "$TEST_DIR" == "$TEMP_ROOT"/backup-scripts.* ]]
trap 'cd "$TEMP_ROOT" && rm -rf -- "$TEST_DIR"' EXIT
cd "$TEST_DIR"

mkdir "$TEST_DIR/bin"
export PATH="$TEST_DIR/bin:$PATH"
export TMPDIR="$TEST_DIR"
export DUMPALL_BACKUP_DIR=./dumpall
export ZIP_PASSWORD=test-only
export AWS_ACCESS_KEY_ID=test-only AWS_SECRET_ACCESS_KEY=test-only AWS_DEFAULT_REGION=test-region
export S3_TARGET_BUCKET_NAME=test-bucket S3_TARGET_DIRECTORY_NAME=test-prefix
export AWS_CALLS="$TEST_DIR/aws-calls"
: >"$AWS_CALLS"

cat >"$TEST_DIR/bin/aws" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >>"$AWS_CALLS"
exit "${AWS_STATUS:-0}"
STUB

cat >"$TEST_DIR/bin/flock" <<'STUB'
#!/bin/bash
[[ "$*" == '-n -E 75 10' ]] || exit 99
exit "${LOCK_STATUS:-0}"
STUB

cat >"$TEST_DIR/bin/pg_dumpall" <<'STUB'
#!/bin/bash
printf '%s\n' 'test dump content'
exit "${DUMP_STATUS:-0}"
STUB

cat >"$TEST_DIR/bin/7z" <<'STUB'
#!/bin/bash
cat >"${@: -1}"
exit "${COMPRESS_STATUS:-0}"
STUB

chmod +x "$TEST_DIR/bin/"*

fail() {
	printf 'FAIL %s\n' "$*" >&2
	exit 1
}

expect_status() {
	local expected="$1" label="$2" output status=0
	shift 2
	output=$("$@" 2>&1) || status=$?
	if [[ "$status" != "$expected" ]]; then
		printf '%s\n' "$output" >&2
		fail "$label returned $status, expected $expected"
	fi
	printf 'PASS %s (exit %s)\n' "$label" "$status"
}

source_sync() {
	bash -c 'source "$1" dumpall false' test-source "$BACKUP_SHELL/sync_to_s3.sh"
}

unset ENABLE_S3_BACKUP
expect_status 0 'S3 unset when sourced' source_sync
ENABLE_S3_BACKUP=0 expect_status 0 'S3 disabled when executed' bash "$BACKUP_SHELL/sync_to_s3.sh" dumpall false
[[ ! -s "$AWS_CALLS" ]] || fail 'Disabled S3 invoked AWS'

export ENABLE_S3_BACKUP=1
AWS_ACCESS_KEY_ID= expect_status 1 'S3 credentials missing' source_sync
LOCK_STATUS=75 expect_status 0 'S3 lock already held' source_sync
LOCK_STATUS=73 expect_status 73 'S3 lock error' source_sync
[[ ! -s "$AWS_CALLS" ]] || fail 'Invalid configuration or lock failure invoked AWS'

AWS_STATUS=23 expect_status 23 'S3 sync failure when sourced' source_sync
[[ $(cat "$AWS_CALLS") == 's3 sync /var/db_backup/dumpall s3://test-bucket/test-prefix/dumpall' ]] || fail 'S3 sync arguments differ'
: >"$AWS_CALLS"

expect_status 0 'S3 sync with delete enabled' bash "$BACKUP_SHELL/sync_to_s3.sh" dumpall true
[[ $(cat "$AWS_CALLS") == 's3 sync --delete /var/db_backup/dumpall s3://test-bucket/test-prefix/dumpall' ]] || fail 'S3 delete arguments differ'
: >"$AWS_CALLS"

DUMP_STATUS=27 expect_status 27 'Dump failure with successful compression' bash "$BACKUP_SHELL/pg_dumpall.sh"
COMPRESS_STATUS=29 expect_status 29 'Compression failure' bash "$BACKUP_SHELL/pg_dumpall.sh"
[[ ! -s "$AWS_CALLS" ]] || fail 'A failed backup invoked AWS'
[[ -z $(find "$DUMPALL_BACKUP_DIR" -type f -print) ]] || fail 'A failed backup left a published archive'
[[ -z $(find . -maxdepth 1 -type d -name '.pg_dumpall.*' -print) ]] || fail 'A failed backup left a staging directory'

ENABLE_S3_BACKUP=0 expect_status 0 'Successful dump without S3' bash "$BACKUP_SHELL/pg_dumpall.sh"
[[ ! -s "$AWS_CALLS" ]] || fail 'A dump with S3 disabled invoked AWS'
archive=$(find "$DUMPALL_BACKUP_DIR" -type f -name '*.7z' -print)
[[ -n "$archive" && $(cat "$archive") == 'test dump content' ]] || fail 'A successful dump did not publish its archive'

DUMPALL_BACKUP_DIR=./failed-sync AWS_STATUS=23 expect_status 23 'Dump propagates S3 failure' bash "$BACKUP_SHELL/pg_dumpall.sh"
[[ $(cat "$AWS_CALLS") == 's3 sync ./failed-sync s3://test-bucket/test-prefix/dumpall' ]] || fail 'Dump did not sync the backup directory'
archive=$(find ./failed-sync -type f -name '*.7z' -print)
[[ -n "$archive" && $(cat "$archive") == 'test dump content' ]] || fail 'S3 failure did not preserve the completed archive'
