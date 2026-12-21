#!/usr/bin/env bash

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

platform=${1:?Usage: security-monitoring.sh PLATFORM REPORT_DIR}
report_dir=${2:?Specify a fresh report directory}
case "$platform" in
linux/amd64 | linux/arm64) ;;
*)
	printf 'Unsupported platform: %s\n' "$platform" >&2
	exit 2
	;;
esac
architecture=${platform#linux/}
project="security-monitoring-$$-$RANDOM"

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
	docker compose --project-name "$project" --env-file .env --profile extra "${files[@]}" "$@"
}

compose_targets() {
	compose "$1" config --no-env-resolution --format json |
		jq -ce --arg configuration "$1" '
			.services | to_entries | map({service: .key, configuration: $configuration,
				image: .value.image, build: .value.build})'
}

retry_once() {
	if "$@"; then
		return
	fi
	sleep 2
	"$@"
}

write_result() {
	jq -n --argjson target "$target" --arg status "$1" --arg reason "${2:-}" \
		--arg subject "$subject" --argjson versions "$versions" --argjson counts "$counts" \
		'{target: $target, status: $status, reason: $reason, subject: $subject,
		  versions: $versions, counts: $counts}' >"$target_dir/result.json"
}

fetch_image() {
	local reference=$1 manifest repository digest image_platform
	if ! manifest=$(retry_once docker buildx imagetools inspect --format '{{json .Manifest}}' "$reference") ||
		! jq -e '(.digest | test("^sha256:[a-f0-9]{64}$")) and ((.manifests // []) | type == "array")' >/dev/null <<<"$manifest"; then
		write_result error 'Registry manifest could not be resolved'
		return 1
	fi

	repository=${reference%@*}
	if [[ ${repository##*/} == *:* ]]; then
		repository=${repository%:*}
	fi
	digest=$(jq -r '.digest' <<<"$manifest")
	subject="$repository@$digest"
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

build_image() {
	local configuration=$1 service=$2 tag=${3:-$project-$2} identity
	if ! compose "$configuration" build --pull --no-cache "$service"; then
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

record_versions() {
	local service=$1 metadata build_info detected
	case "$service" in
	cron-backup)
		if build_info=$(docker run --rm --network none --read-only --entrypoint /bin/cat "$subject" \
			/usr/local/share/pg-rman-revision /usr/local/share/postgresql-client-version /usr/local/share/aws-cli-version); then
			detected=$(jq -n --arg info "$build_info" '$info | split("\n") |
				{pg_rman_commit: .[0], postgresql_client: .[1], aws_cli: .[2]}') || return 1
		else
			detected='{"pg_rman_commit":null,"postgresql_client":null,"aws_cli":null}'
		fi
		;;
	postgres-db | pleasanter-web | codedefiner | https-portal)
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

mkdir -p "$report_dir"
# Combine identical build definitions before dropping configuration fields from the report.
models=$(compose_targets base && compose_targets https && compose_targets geo)
jq -se '
	add | group_by(if .service == "devtools" then ["deferred", .service]
		elif .build != null then ["build", .service, .image, .build]
		elif .image != null then ["pull", .image] else ["missing", .service] end) |
	map(.[0] as $first | {image: $first.image,
		kind: (if $first.service == "devtools" then "deferred" elif $first.build != null then "build" else "pull" end),
		build_args: ($first.build.args // {} | with_entries(select(.key == "POSTGRES_VERSION" or .key == "PG_RMAN_VERSION"))),
		usages: map({service, configuration})}) |
	select(length > 0)' <<<"$models" >"$report_dir/targets.json"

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

exit "$failed"
