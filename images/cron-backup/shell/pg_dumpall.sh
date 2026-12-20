#!/bin/bash

set -eo pipefail

SCRIPT_DIR=$(
	cd "$(dirname "$0")" || exit 1
	pwd
)
# shellcheck source=images/cron-backup/shell/common.sh
source "${SCRIPT_DIR}/common.sh"
# shellcheck source=images/cron-backup/shell/pg_rman_env.sh
source "${SCRIPT_DIR}/pg_rman_env.sh"

# ローカルにバックアップファイルを残しておく日数
PERIOD='+2'

# バックアップ先ディレクトリ
SAVEPATH_BASE="${DUMPALL_BACKUP_DIR:-/var/db_backup/dumpall}"
# 日付
DATE=$(date '+%Y%m%d-%H%M%S')
# 先頭文字
PREFIX='postgres-'
# 拡張子
EXT='.sql'

#バックアップディレクトリ作成
SAVEPATH=$SAVEPATH_BASE/$(date '+%Y%m')/
log_info "pg_dumpall backup started. host=${DB_HOST} port=${DB_PORT} user=${DB_USER} savepath=${SAVEPATH}"
mkdir -p "$SAVEPATH"

# バックアップ実行
BACKUP_FILE_NAME=$PREFIX$DATE$EXT
BACKUP_FILE=$SAVEPATH$PREFIX$DATE$EXT
STAGING_DIR=$(mktemp -d "$(dirname "$SAVEPATH_BASE")/.pg_dumpall.XXXXXX")
STAGED_ARCHIVE="$STAGING_DIR/$BACKUP_FILE_NAME.7z"
trap 'rm -f -- "$STAGED_ARCHIVE"; rmdir -- "$STAGING_DIR"' EXIT

log_info "Creating dump archive: ${BACKUP_FILE}.7z"
time nice -n 19 pg_dumpall -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USER" | nice -n 19 7z a -mx=3 -mhe=on -p"$ZIP_PASSWORD" -si"$BACKUP_FILE_NAME" "$STAGED_ARCHIVE"
mv -f -- "$STAGED_ARCHIVE" "$BACKUP_FILE.7z"

# 保存期間が過ぎたファイルの削除
log_info "Deleting old dump files. retention=${PERIOD} base=${SAVEPATH_BASE}"
find "$SAVEPATH_BASE" -type f -daystart -mtime "$PERIOD" -exec rm {} \;

# 空になったディレクトリを消去
log_info "Removing empty directories under ${SAVEPATH_BASE}"
find "$SAVEPATH_BASE" -type d -empty -delete

# S3同期を行う
log_info "Starting optional S3 sync for dumpall"
# shellcheck source=images/cron-backup/shell/sync_to_s3.sh
source "${SCRIPT_DIR}/sync_to_s3.sh" dumpall false "$SAVEPATH_BASE"
