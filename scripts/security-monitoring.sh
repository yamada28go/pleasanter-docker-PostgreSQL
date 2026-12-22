#!/usr/bin/env bash

# Compose で使うイメージを Trivy で検査し、脆弱性一覧と SBOM を保存する。
# 検査だけを行う例は bash scripts/security-monitoring.sh linux/amd64 REPORT_DIR
# デプロイは bash scripts/security-monitoring.sh deploy [base|https|geo] [--migrate]
# --migrate 指定時は、検査に通った CodeDefiner で DB 定義を初期化または更新する。

set -euo pipefail

# どこから呼び出しても、Compose ファイルと .env はリポジトリルートから読む。
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# デプロイでは接続先の Docker Engine からアーキテクチャを取得する。
# GitHub Actions の週次検査では、ランナー側から対象とレポート先を受け取る。
deploy=false
migrate=false
project="security-monitoring-$$-$RANDOM"
if [[ ${1:-} == deploy ]]; then
	deploy=true
	shift
	configuration=${1:-base}
	case "$configuration" in
	base | https | geo) ;;
	*)
		printf 'Usage: %s deploy [base|https|geo] [--migrate]\n' "$0" >&2
		exit 2
		;;
	esac
	case "${2:-}" in
	'') ;;
	--migrate) migrate=true ;;
	*)
		printf 'Unknown deployment option: %s\n' "$2" >&2
		exit 2
		;;
	esac
	if (($# > 2)); then
		printf 'Unexpected deployment arguments\n' >&2
		exit 2
	fi
	for command_name in docker flock git jq trivy; do
		if ! command -v "$command_name" >/dev/null 2>&1; then
			printf 'Required for deployment: %s\n' "$command_name" >&2
			exit 2
		fi
	done
	platform=$(docker version --format '{{.Server.Os}}/{{.Server.Arch}}')
	mkdir -p .ai-work
	report_dir=$(mktemp -d "$PWD/.ai-work/deploy-XXXXXXXX")
	printf 'Deployment scan reports: %s\n' "$report_dir"
else
	platform=${1:?Usage: security-monitoring.sh PLATFORM REPORT_DIR}
	report_dir=${2:?Specify a fresh report directory}
fi
case "$platform" in
linux/amd64 | linux/arm64) ;;
*)
	printf 'Unsupported platform: %s\n' "$platform" >&2
	exit 2
	;;
esac
architecture=${platform#linux/}

# 基本構成に HTTPS、Geo の順で上書きファイルを重ねる。
# 週次検査では extra プロファイルを含め、配備先とは別のプロジェクト名を使う。
# デプロイでは配備先のプロジェクトを使い、extra は必要な呼び出しだけで有効にする。
compose() {
	local configuration=$1
	shift
	local files=(-f docker-compose.yml)
	if [[ $configuration != base ]]; then
		files+=(-f docker-compose.https-portal.yml)
	fi
	if [[ $configuration == geo ]]; then
		files+=(-f docker-compose.https-portal.geo.yml)
	fi
	if [[ $deploy == true ]]; then
		COMPOSE_PROFILES='' docker compose --env-file .env "${files[@]}" "$@"
	else
		docker compose --project-name "$project" --env-file .env --profile extra "${files[@]}" "$@"
	fi
}

# .env によるイメージ名の展開は使い、サービスの env_file の内容は展開せずに対象を抽出する。
compose_targets() {
	local configuration=$1
	shift
	compose "$configuration" "$@" config --no-env-resolution --format json |
		jq -ce --arg configuration "$configuration" '
			.services | to_entries | map({service: .key, configuration: $configuration,
				image: .value.image, build: .value.build})'
}

# レジストリへの通信が一時的に失敗した場合に備え、2 秒後に一度だけ再試行する。
retry_once() {
	if "$@"; then
		return
	fi
	sleep 2
	"$@"
}

# 対象ごとの判定を保存する。subject には検査した digest かローカルのイメージ ID が入る。
write_result() {
	jq -n --argjson target "$target" --arg status "$1" --arg reason "${2:-}" \
		--arg subject "$subject" --argjson versions "$versions" --argjson counts "$counts" \
		'{target: $target, status: $status, reason: $reason, subject: $subject,
		  versions: $versions, counts: $counts}' >"$target_dir/result.json"
}

# 可変タグを、対象プラットフォームのマニフェストの digest に解決してから pull する。
fetch_image() {
	local reference=$1 manifest repository digest image_platform
	if ! manifest=$(retry_once docker buildx imagetools inspect --format '{{json .Manifest}}' "$reference") ||
		! jq -e '(.digest | test("^sha256:[a-f0-9]{64}$")) and ((.manifests // []) | type == "array")' >/dev/null <<<"$manifest"; then
		write_result error 'Registry manifest could not be resolved'
		return 1
	fi

	# タグと digest を外す。レジストリ名にポート番号があれば残す。
	repository=${reference%@*}
	if [[ ${repository##*/} == *:* ]]; then
		repository=${repository%:*}
	fi
	digest=$(jq -r '.digest' <<<"$manifest")
	subject="$repository@$digest"
	# 複数アーキテクチャの一覧からは、対象の個別マニフェストを選ぶ。
	# 単一マニフェストの場合は、イメージ設定で OS とアーキテクチャを確認する。
	if jq -e 'has("manifests") and .manifests != null' >/dev/null <<<"$manifest"; then
		digest=$(jq -r --arg architecture "$architecture" '
			first(.manifests[] | select(.platform.os == "linux" and .platform.architecture == $architecture) | .digest) // empty' <<<"$manifest")
		if [[ -z $digest ]]; then
			write_result unavailable "Registry index does not offer $platform"
			return 1
		fi
		if [[ ! $digest =~ ^sha256:[a-f0-9]{64}$ ]]; then
			write_result error 'Invalid platform manifest digest'
			return 1
		fi
		subject="$repository@$digest"
	else
		if ! image_platform=$(retry_once docker buildx imagetools inspect --format '{{json .Image}}' "$subject" |
			jq -er 'select((.os | type) == "string" and (.architecture | type) == "string") | "\(.os)/\(.architecture)"'); then
			write_result error 'Single-platform image metadata could not be resolved'
			return 1
		fi
		if [[ $image_platform != "$platform" ]]; then
			write_result unavailable "Registry image is $image_platform"
			return 1
		fi
	fi

	if ! retry_once docker pull --platform "$platform" "$subject"; then
		write_result error 'Image pull failed'
		return 1
	fi
}

# 自作イメージは Compose のビルド引数を使い、取得したローカルのイメージ ID を検査に渡す。
build_image() {
	local configuration=$1 service=$2 tag=${3:-$project-$2} identity
	local options=()
	if [[ $deploy == true ]]; then
		# 検査前に現在の配備用タグへ上書きしないよう、候補専用のタグでビルドする。
		tag="$project-$service"
		local build_override="$target_dir/build-override.json"
		jq -n --arg service "$service" --arg tag "$tag" --arg platform "$platform" \
			'{services: {($service): {image: $tag, platform: $platform}}}' >"$build_override" || return 1
		options=(-f "$build_override" --profile extra)
	fi
	if ! compose "$configuration" "${options[@]}" build --pull --no-cache "$service"; then
		write_result error 'Compose build failed'
		return 1
	fi
	if ! identity=$(docker image inspect --format '{{.Os}}/{{.Architecture}} {{.Id}}' "$tag") ||
		[[ ! $identity =~ ^$platform\ sha256:[a-f0-9]{64}$ ]]; then
		write_result error 'Built image ID or architecture could not be verified'
		return 1
	fi
	subject=${identity#* }
}

# 公式のセキュリティ告知と照合できるよう、製品や同梱ツールのバージョンを採取する。
record_versions() {
	local service=$1 metadata build_info detected
	case "$service" in
	cron-backup)
		# ビルド時に記録した情報を、ネットワークなしの一時コンテナから読む。
		if build_info=$(docker run --rm --pull never --network none --read-only --entrypoint /bin/cat "$subject" \
			/usr/local/share/pg-rman-revision /usr/local/share/postgresql-client-version /usr/local/share/aws-cli-version); then
			detected=$(jq -n --arg info "$build_info" '$info | split("\n") |
				{pg_rman_commit: .[0], postgresql_client: .[1], aws_cli: .[2]}') || return 1
		else
			detected='{"pg_rman_commit":null,"postgresql_client":null,"aws_cli":null}'
		fi
		;;
	postgres-db | pleasanter-web | codedefiner | https-portal)
		# Pleasanter と CodeDefiner は SBOM の製品パッケージを優先する。
		# 対象製品の配布元と一致するときだけ OCI ラベルを使い、ベース OS の版との混同を防ぐ。
		metadata=$(docker image inspect --format '{{json .Config}}' "$subject") || metadata='{}'
		detected=$(jq -c --arg service "$service" --slurpfile sbom "$target_dir/sbom.cdx.json" '
			def env($name): first(.Env[]? | select(startswith($name + "=")) | split("=")[1]) // null;
			def component($name): [$sbom[0].components[]? | select(.name == $name) | .version | strings] |
				unique | if length == 1 then .[0] else null end;
			def image_version($source):
				if (.Labels["org.opencontainers.image.source"] // "" | ascii_downcase | rtrimstr("/")) == $source
				then .Labels["org.opencontainers.image.version"] else null end;
			if $service == "postgres-db" then {postgresql: env("PG_VERSION")}
			elif $service == "https-portal" then {https_portal: image_version("https://github.com/steveltn/https-portal"),
				nginx: (component("nginx") // component("nginx-core") // env("NGINX_VERSION"))}
			elif $service == "codedefiner" then {codedefiner: (component("Implem.CodeDefiner") // image_version("https://github.com/implem/implem.pleasanter"))}
			else {pleasanter: (component("Implem.Pleasanter") // image_version("https://github.com/implem/implem.pleasanter"))} end' <<<"$metadata") || return 1
		;;
	*) detected='{}' ;;
	esac
	versions=$detected
}

# 1 対象分の取得・検査・保存を担当する。失敗は結果に記録し、呼び出し元で次の対象に進む。
scan_target() {
	local configuration service reference kind calculated_counts
	configuration=$(jq -r '.usages[0].configuration' <<<"$target")
	service=$(jq -r '.usages[0].service' <<<"$target")
	reference=$(jq -r '.image // empty' <<<"$target")
	kind=$(jq -r '.kind' <<<"$target")
	if [[ $kind == deferred ]]; then
		write_result deferred 'Development image is planned for the next stage'
		return
	fi
	if [[ $db_ready != true ]]; then
		write_result error 'Trivy vulnerability database is unavailable'
		return 1
	fi
	if [[ $kind == build ]]; then
		build_image "$configuration" "$service" "$reference" || return 1
	elif [[ -n $reference ]]; then
		fetch_image "$reference" || return 1
	else
		write_result error 'Compose service has neither an image nor a build'
		return 1
	fi

	# 取得済みのイメージを検査し、結果の形式を確認してから保存用の JSON に移す。
	# 脆弱性の検出内容は件数に集計し、環境変数を含むイメージ設定はレポートから外す。
	local trivy_image=(trivy image --image-src docker --platform "$platform" --skip-db-update --no-progress --timeout 10m)
	if ! "${trivy_image[@]}" --scanners vuln --exit-code 0 --format json --output "$target_dir/vulnerabilities.partial" "$subject" ||
		! jq -e 'select(.SchemaVersion == 2 and (.ArtifactName | type == "string") and ((.Results // []) | type == "array")) |
			del(.Metadata.ImageConfig)' "$target_dir/vulnerabilities.partial" >"$target_dir/vulnerabilities.filtered"; then
		write_result error 'Vulnerability scan failed or emitted invalid JSON'
		return 1
	fi
	mv -- "$target_dir/vulnerabilities.filtered" "$target_dir/vulnerabilities.json" || return 1
	rm -f -- "$target_dir/vulnerabilities.partial"
	calculated_counts=$(jq -c '[.Results[]?.Vulnerabilities[]?] |
		{critical: map(select(.Severity == "CRITICAL")) | length,
		 critical_fixed: map(select(.Severity == "CRITICAL" and (.FixedVersion // "") != "")) | length,
		 high_fixed: map(select(.Severity == "HIGH" and (.FixedVersion // "") != "")) | length,
		 high_unfixed: map(select(.Severity == "HIGH" and (.FixedVersion // "") == "")) | length}' \
		"$target_dir/vulnerabilities.json") || return 1
	counts=$calculated_counts
	# 同じイメージの SBOM を生成し、バージョン照合にも使う。
	if ! "${trivy_image[@]}" --format cyclonedx --output "$target_dir/sbom.partial" "$subject" ||
		! jq -e '.bomFormat == "CycloneDX" and (.specVersion | type == "string")' "$target_dir/sbom.partial" >/dev/null; then
		write_result error 'SBOM generation failed or emitted invalid JSON'
		return 1
	fi
	mv -- "$target_dir/sbom.partial" "$target_dir/sbom.cdx.json" || return 1
	if ! record_versions "$service"; then
		write_result error 'Component versions could not be recorded'
		return 1
	fi
	write_result scanned
}

# 全対象を検査でき、CRITICAL と修正版のある HIGH がゼロの場合にだけ配備を進める。
deploy_images() (
	local lock_file="$report_dir/compose.scanned.yml"
	local images actual
	local results=("$report_dir"/target-*/result.json)
	if ! jq -es 'length > 0 and all(.[]; .status == "scanned" and .counts.critical == 0 and .counts.high_fixed == 0)' \
		"${results[@]}" >/dev/null; then
		printf 'Deployment blocked by the image scan policy. See %s\n' "$report_dir/summary.md" >&2
		return 1
	fi

	# サービスごとに検査済みのイメージ参照を固定し、起動時の再ビルドと再取得を防ぐ。
	images=$(jq -cs '[.[] | .subject as $image | .target.usages[] | {key: .service, value: $image}] | from_entries' "${results[@]}") || return 1
	jq -nr --argjson images "$images" --arg platform "$platform" '
		"services:", ($images | to_entries[] |
		"  \(.key|@json):\n    image: \(.value|@json)\n    platform: \($platform|@json)\n    pull_policy: never\n    build: !reset null")' >"$lock_file" || return 1

	local options=(-f "$lock_file")
	if [[ $migrate == true ]]; then
		options+=(--profile extra)
	fi
	# 同じチェックアウトからのサービス再作成と DB マイグレーションが重ならないようにする。
	exec 9>.ai-work/deploy.lock
	if ! flock -n 9; then
		printf 'Could not acquire the deployment lock. Check flock and any active deployment.\n' >&2
		return 1
	fi
	# 実際に起動に使う Compose 設定で、対象、イメージ、アーキテクチャが検査時と一致するか確認する。
	if ! actual=$(compose "$configuration" "${options[@]}" config --no-env-resolution --format json) ||
		! jq -e --argjson images "$images" --arg platform "$platform" --argjson migrate "$migrate" '
			.services | del(.devtools) | if $migrate then . else del(.codedefiner) end |
			(map_values(.image) == $images) and all(.[]; .build == null and .pull_policy == "never" and .platform == $platform)' \
			>/dev/null <<<"$actual"; then
		printf 'Deployment blocked because Compose did not resolve the scanned images.\n' >&2
		return 1
	fi

	# マイグレーションを指定された場合は、DB が正常になってから CodeDefiner を実行する。
	# CodeDefiner が失敗した場合は、残りのサービスの起動に進まない。
	if [[ $migrate == true ]]; then
		compose "$configuration" -f "$lock_file" up -d --wait --no-build --pull never --no-deps postgres-db || return 1
		compose "$configuration" -f "$lock_file" run --rm -T --no-deps --pull never codedefiner _rds /y /l ja /z Asia/Tokyo || return 1
	fi
	compose "$configuration" -f "$lock_file" up -d --no-build --pull never
)

# 検査対象一覧を作る。週次検査は 3 構成、デプロイは選択した構成だけを対象にする。
# CodeDefiner はデプロイで --migrate を指定したときに追加する。
mkdir -p "$report_dir"
if [[ $deploy == true ]]; then
	models=$(compose_targets "$configuration")
	if [[ $migrate == true ]]; then
		migration_target=$(compose_targets "$configuration" --profile extra | jq -ce 'map(select(.service == "codedefiner")) | select(length == 1)')
		models+=$'\n'"$migration_target"
	fi
else
	models=$(compose_targets base && compose_targets https && compose_targets geo)
fi
# 同じイメージ参照やビルド設定は 1 回にまとめ、利用するサービスと構成は一覧に残す。
# ビルド引数はバージョン照合に使う項目だけをレポートに出す。
jq -se '
	add | group_by(if .service == "devtools" then ["deferred", .service]
		elif .build != null then ["build", .service, .image, .build]
		elif .image != null then ["pull", .image] else ["missing", .service] end) |
	map(.[0] as $first | {image: $first.image,
		kind: (if $first.service == "devtools" then "deferred" elif $first.build != null then "build" else "pull" end),
		build_args: ($first.build.args // {} | with_entries(select(.key == "POSTGRES_VERSION" or .key == "PG_RMAN_VERSION"))),
		usages: map({service, configuration})}) |
	select(length > 0)' <<<"$models" >"$report_dir/targets.json"

# イメージの検査前に脆弱性 DB を更新し、DB の更新日時と検査条件を記録する。
export TRIVY_CACHE_DIR="${TRIVY_CACHE_DIR:-$report_dir/trivy-cache}"
db_ready=false
db_updated=''
trivy_version=$(trivy --version) || trivy_version=''
trivy_version=${trivy_version%%$'\n'*}
if [[ -n $trivy_version ]] && trivy image --download-db-only --no-progress &&
	db_updated=$(jq -er '.UpdatedAt | strings | select(length > 0)' "$TRIVY_CACHE_DIR/db/metadata.json"); then
	db_ready=true
fi
commit=$(git rev-parse HEAD)
jq -n --arg platform "$platform" --arg commit "$commit" --arg time "$(date -u +%FT%TZ)" \
	--arg version "$trivy_version" --arg updated "$db_updated" \
	'{platform: $platform, commit: $commit, scanned_at: $time, trivy: $version, db_updated_at: $updated}' \
	>"$report_dir/run.json"

# 対象ごとに出力先と状態を初期化する。途中で失敗しても、ほかの対象の結果を残す。
failed=0
number=0
targets=$(jq -c '.[]' "$report_dir/targets.json")
while IFS= read -r target; do
	number=$((number + 1))
	target_dir="$report_dir/target-$number"
	mkdir "$target_dir"
	subject=''
	versions='{}'
	counts='null'
	if ! scan_target; then
		failed=1
		if [[ ! -s $target_dir/result.json ]]; then
			write_result error 'Could not produce a complete scan report'
		fi
	fi
done <<<"$targets"

# 人が確認するための一覧を summary.md に残し、Actions では Job Summary にも表示する。
{
	printf '### Container security scan · %s\n\n' "$platform"
	printf 'Vulnerability DB updated: %s\n\n' "${db_updated:-unavailable}"
	printf '| Service and configuration | Scanned image | Status | Critical (total / fix available) | High (fix available / unavailable) | Versions |\n'
	printf '| --- | --- | --- | ---: | ---: | --- |\n'
	jq -r '
		def cell: tostring | gsub("[\\r\\n|<>&]"; " ");
		[([.target.usages[] | "\(.service) (\(.configuration))"] | join(", ")),
		 (.subject | if . == "" then "—" else . end),
		 (if .reason == "" then .status else "\(.status): \(.reason)" end),
		 (if .counts then "\(.counts.critical) / \(.counts.critical_fixed)" else "—" end),
		 (if .counts then "\(.counts.high_fixed) / \(.counts.high_unfixed)" else "—" end),
		 (.versions | to_entries | map("\(.key): \(.value // "review required")") | join(", "))] |
		map(cell) | "| " + join(" | ") + " |"' "$report_dir"/target-*/result.json
} | tee "$report_dir/summary.md" >>"${GITHUB_STEP_SUMMARY:-/dev/stdout}"

# 検査のみの場合は検査エラーを終了コードに反映する。
# デプロイでは全対象の検査後に、重大度による停止条件も適用する。
if [[ $deploy == true && $failed == 0 ]]; then
	deploy_images
fi
exit "$failed"
