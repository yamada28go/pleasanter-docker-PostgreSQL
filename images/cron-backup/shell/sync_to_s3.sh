#!/bin/bash

# source で呼ばれた場合も、終了ステータスとロックをこの処理内に閉じ込める。
(
	SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit "$?"
	# shellcheck source=images/cron-backup/shell/common.sh
	source "${SCRIPT_DIR}/common.sh" || exit "$?"

	if [[ "${ENABLE_S3_BACKUP:-}" != "1" ]]; then
		log_info "S3 sync disabled (ENABLE_S3_BACKUP is not 1)"
		exit 0
	fi

	if ! command -v aws >/dev/null 2>&1; then
		log_error "aws command not found"
		exit 1
	fi

	for required_var in AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY S3_TARGET_BUCKET_NAME S3_TARGET_DIRECTORY_NAME; do
		if [[ -z "${!required_var:-}" ]]; then
			log_error "Required environment variable is not set: ${required_var}"
			exit 1
		fi
	done

	if [[ -z "${AWS_DEFAULT_REGION:-${AWS_REGION:-}}" ]]; then
		log_error "Required environment variable is not set: AWS_DEFAULT_REGION or AWS_REGION"
		exit 1
	fi

	exec 10>"${TMPDIR:-/tmp}/s3sync.lock" || exit "$?"
	lock_status=0
	flock -n -E 75 10 || lock_status=$?
	case "$lock_status" in
	0) ;;
	75)
		log_warn "Another S3 sync is already running. skip"
		exit 0
		;;
	*)
		log_error "Could not acquire S3 sync lock (exit ${lock_status})"
		exit "$lock_status"
		;;
	esac

	sync_target="$1"
	local_path="${3:-/var/db_backup/${sync_target}}"
	s3_path="s3://${S3_TARGET_BUCKET_NAME}/${S3_TARGET_DIRECTORY_NAME}/${sync_target}"
	aws_args=(s3 sync)
	if [[ "$2" == "true" ]]; then
		aws_args+=(--delete)
	fi

	log_info "Starting S3 sync to ${s3_path}"
	if aws "${aws_args[@]}" "$local_path" "$s3_path"; then
		log_info "S3 sync finished"
	else
		sync_status=$?
		log_error "S3 sync failed (exit ${sync_status})"
		exit "$sync_status"
	fi
)
