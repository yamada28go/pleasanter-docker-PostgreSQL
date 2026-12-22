#!/usr/bin/env bash

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch/bin"
export PATH="$scratch/bin:$PATH"
printf -v POSTGRES_DIGEST 'sha256:%064d' 1
printf -v ARM_DIGEST 'sha256:%064d' 2
printf -v SINGLE_DIGEST 'sha256:%064d' 3
printf -v BUILT_ID 'sha256:%064d' 4
export POSTGRES_DIGEST ARM_DIGEST SINGLE_DIGEST BUILT_ID
export STUB_LOG="$scratch/docker.log"

cat >"$scratch/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$STUB_LOG"
case "$1 $2" in
'version --format')
	printf '%s\n' linux/amd64
	;;
'compose --project-name' | 'compose --env-file')
	lock=''
	for argument in "$@"; do
		if [[ $argument == */compose.scanned.yml ]]; then
			lock=$argument
		fi
	done
	if [[ " $* " == *' config '* ]]; then
		if [[ -n $lock ]]; then
			# Read the image references that would reach Compose in the real deployment.
			awk '/^  "[^ ]+":$/ {service=$1; sub(/:$/, "", service)} /^    image: / {print "{" service ":" $2 "}"}' "$lock" |
				jq -s --arg scenario "${STUB_FAILURE:-}" '{services: (add |
					map_values({image: ., pull_policy: "never", platform: "linux/amd64"}))} |
					if $scenario == "deploy-drift" then .services["postgres-db"].image = "postgres:latest" else . end'
			exit
		fi
		jq -n --arg args " $* " '
			{services: {"postgres-db": {image: "postgres:18-alpine"},
				"pleasanter-web": {image: "implem/pleasanter:latest"},
				codedefiner: {image: "implem/pleasanter:codedefiner"},
				"cron-backup": {build: {context: "/workspace/images/cron-backup", args: {POSTGRES_VERSION: "18", PG_RMAN_VERSION: "V1.3.19", PRIVATE: "must-not-be-published"}}},
				devtools: {build: {context: "/workspace"}}}}
			| if $args | contains(" docker-compose.https-portal.yml ") then .services["https-portal"] = {image: "example.test:5000/portal:1"} else . end
			| if $args | contains(" docker-compose.https-portal.geo.yml ") then .services["new-service"] = {image: "example.test:5000/portal:1"} else . end
			| if $args | contains(" --profile extra ") then . else del(.services.codedefiner, .services.devtools) end'
	elif [[ $* == *' build --pull --no-cache cron-backup' ]]; then
		[[ ${STUB_FAILURE:-} != build ]]
	elif [[ " $* " == *' up -d '* || " $* " == *' run --rm '* ]]; then
		[[ -f $lock && " $* " == *' --pull never '* ]]
		if [[ " $* " == *' run --rm '* && ${STUB_FAILURE:-} == deploy-migration-error ]]; then
			exit 1
		fi
	else
		printf 'Unexpected Compose command: %s\n' "$*" >&2
		exit 1
	fi
	;;
'buildx imagetools')
	if [[ $5 == '{{json .Image}}' && $6 == "implem/pleasanter@$SINGLE_DIGEST" ]]; then
		printf '%s\n' '{"os":"linux","architecture":"amd64"}'
	elif [[ $5 != '{{json .Manifest}}' ]]; then
		exit 1
	elif [[ $6 == implem/pleasanter:codedefiner ]]; then
		jq -n --arg digest "$SINGLE_DIGEST" '{digest: $digest}'
	else
		jq -n --arg amd "$POSTGRES_DIGEST" --arg arm "$ARM_DIGEST" --arg index "$SINGLE_DIGEST" '
			{digest: $index, manifests: [{digest: $arm, platform: {os:"linux", architecture:"arm64"}},
			 {digest: $amd, platform: {os:"linux", architecture:"amd64"}}]}'
	fi
	;;
'pull --platform')
	[[ $4 == *@sha256:* ]]
	[[ ${STUB_FAILURE:-} != pull || $4 != postgres@* ]]
	;;
'image inspect')
	if [[ $4 == '{{.Os}}/{{.Architecture}} {{.Id}}' ]]; then
		[[ $5 == security-monitoring-*-cron-backup ]]
		printf '%s %s\n' "$STUB_PLATFORM" "$BUILT_ID"
	else
		printf '%s\n' '{"Env":["PG_VERSION=18.1"],"Labels":{"org.opencontainers.image.version":"24.04","org.opencontainers.image.source":"https://launchpad.net/cloud-images"}}'
	fi
	;;
'run --rm')
	[[ " $* " == *' --network none --read-only --entrypoint /bin/cat '* ]]
	printf '%040d\n18.1-1.pgdg13+1\naws-cli/2.30.0\n' 5
	;;
*) printf 'Unexpected Docker command: %s\n' "$*" >&2; exit 1 ;;
esac
STUB

cat >"$scratch/bin/trivy" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
if [[ $1 == --version ]]; then
	printf '%s\n' 'Version: fixture'
	exit
fi
shift
if [[ $1 == --download-db-only ]]; then
	[[ ${STUB_FAILURE:-} != db ]] || exit 1
	mkdir -p "$TRIVY_CACHE_DIR/db"
	printf '%s\n' '{"UpdatedAt":"2026-12-21T00:00:00Z"}' >"$TRIVY_CACHE_DIR/db/metadata.json"
	exit
fi
[[ " $* " == *' --image-src docker '* ]]
[[ " $* " == *' --timeout 10m '* ]]
while (($# > 1)); do
	case "$1" in
	--format) format=$2; shift ;;
	--output) output=$2; shift ;;
	esac
	shift
done
subject=$1
[[ $subject == *@sha256:* || $subject == "$BUILT_ID" ]]
if [[ $format == cyclonedx ]]; then
	if [[ ${STUB_FAILURE:-} == sbom && $subject == postgres@* ]]; then
		exit 1
	fi
	if [[ $subject == implem/pleasanter@* && $subject != "implem/pleasanter@$SINGLE_DIGEST" ]]; then
		printf '%s\n' '{"bomFormat":"CycloneDX","specVersion":"1.6","components":[{"name":"Implem.Pleasanter","version":"1.5.11.0"}]}' >"$output"
	else
		printf '%s\n' '{"bomFormat":"CycloneDX","specVersion":"1.6","components":[{"name":"nginx","version":"1.28"}]}' >"$output"
	fi
elif [[ $subject == postgres@* ]]; then
	if [[ ${STUB_FAILURE:-} == json ]]; then
		printf '%s\n' '{}' >"$output"
		exit 0
	fi
	if [[ ${STUB_FAILURE:-} == deploy-* ]]; then
		case "$STUB_FAILURE" in
		deploy-critical) finding='{"Severity":"CRITICAL"}' ;;
		deploy-high) finding='{"Severity":"HIGH","FixedVersion":"1.2"}' ;;
		*) finding='{"Severity":"HIGH"}' ;;
		esac
		jq -n --argjson finding "$finding" '{SchemaVersion:2, ArtifactName:"postgres", Results:[{Vulnerabilities:[$finding]}]}' >"$output"
		exit
	fi
	cat >"$output" <<'JSON'
{"SchemaVersion":2,"ArtifactName":"postgres","Metadata":{"ImageConfig":{"config":{"Env":["PRIVATE=must-not-be-published"]}}},"Results":[{"Vulnerabilities":[{"Severity":"CRITICAL"},{"Severity":"HIGH","FixedVersion":"1.2"},{"Severity":"HIGH"}]}]}
JSON
else
	printf '%s\n' '{"SchemaVersion":2,"ArtifactName":"fixture"}' >"$output"
fi
STUB

printf '#!/usr/bin/env bash\nexit 0\n' >"$scratch/bin/sleep"
chmod +x "$scratch/bin/"*

run_scan() {
	local scenario=$1 expected=$2
	report="$scratch/$scenario"
	local actual=0
	: >"$STUB_LOG"
	STUB_FAILURE=$scenario STUB_PLATFORM="${3:-linux/amd64}" \
		TRIVY_CACHE_DIR="$report/trivy-cache" \
		GITHUB_STEP_SUMMARY="$scratch/$scenario.summary" \
		bash scripts/security-monitoring.sh "${3:-linux/amd64}" "$report" || actual=$?
	if [[ $actual != "$expected" ]]; then
		printf '%s: expected exit %s, got %s\n' "$scenario" "$expected" "$actual" >&2
		exit 1
	fi
}

assert_result() {
	local service=$1 filter=$2
	jq -es --arg service "$service" "any(.[]; any(.target.usages[]; .service == \$service) and ($filter))" \
		"$report"/target-*/result.json >/dev/null
}

run_scan clean 0
jq -e 'length == 6 and (map(select(.kind == "build"))[0].build_args == {PG_RMAN_VERSION:"V1.3.19", POSTGRES_VERSION:"18"})' \
	"$report/targets.json" >/dev/null
[[ $(grep -Fc "pull --platform linux/amd64 example.test:5000/portal@$POSTGRES_DIGEST" "$STUB_LOG") == 1 ]]
assert_result postgres-db '.status == "scanned" and .counts == {critical:1, critical_fixed:0, high_fixed:1, high_unfixed:1}'
assert_result codedefiner '.status == "scanned" and .counts.critical == 0 and .versions.codedefiner == null'
assert_result pleasanter-web '.status == "scanned" and .versions.pleasanter == "1.5.11.0"'
assert_result cron-backup '.status == "scanned" and .versions.postgresql_client == "18.1-1.pgdg13+1" and (.versions.pg_rman_commit | length == 40) and .versions.aws_cli == "aws-cli/2.30.0"'
assert_result https-portal '.status == "scanned" and .versions.nginx == "1.28" and (.target.usages | length == 3)'
assert_result devtools '.status == "deferred"'
grep -Fq 'review required' "$report/summary.md"
if grep -Fq 'must-not-be-published' "$report/targets.json" "$report"/target-*/vulnerabilities.json; then
	printf '%s\n' 'Unexpected private field in published reports' >&2
	exit 1
fi

run_scan pull 1
assert_result postgres-db '.status == "error" and .reason == "Image pull failed"'
assert_result cron-backup '.status == "scanned"'
run_scan build 1
assert_result cron-backup '.status == "error" and .reason == "Compose build failed"'
assert_result postgres-db '.status == "scanned"'
run_scan json 1
assert_result postgres-db '.status == "error" and (.reason | contains("invalid JSON"))'
assert_result pleasanter-web '.status == "scanned"'
run_scan sbom 1
assert_result postgres-db '.status == "error" and .counts.critical == 1'
[[ $(find "$report" -name vulnerabilities.json | wc -l) -eq 5 ]]
run_scan db 1
assert_result postgres-db '.status == "error" and (.reason | contains("database"))'
if grep -q '^pull ' "$STUB_LOG"; then
	printf '%s\n' 'Unexpected pulls after the vulnerability database failed' >&2
	exit 1
fi

run_scan unsupported 1 linux/arm64
grep -Fq "pull --platform linux/arm64 postgres@$ARM_DIGEST" "$STUB_LOG"
assert_result codedefiner '.status == "unavailable" and (.reason | contains("linux/amd64"))'
assert_result cron-backup '.status == "scanned"'

git_dir=$(git rev-parse --absolute-git-dir)
mkdir -p "$scratch/deploy-repo/scripts"
cp scripts/security-monitoring.sh "$scratch/deploy-repo/scripts/"

run_deploy() {
	local scenario=$1 expected=$2 actual=0
	shift 2
	: >"$STUB_LOG"
	GIT_DIR="$git_dir" STUB_FAILURE=$scenario STUB_PLATFORM=linux/amd64 \
		TRIVY_CACHE_DIR="$scratch/$scenario-cache" GITHUB_STEP_SUMMARY="$scratch/$scenario.summary" \
		bash "$scratch/deploy-repo/scripts/security-monitoring.sh" deploy "$@" >"$scratch/$scenario.log" || actual=$?
	if [[ $actual != "$expected" ]]; then
		cat "$scratch/$scenario.log" >&2
		printf '%s: expected exit %s, got %s\n' "$scenario" "$expected" "$actual" >&2
		exit 1
	fi
	report=$(sed -n 's/^Deployment scan reports: //p' "$scratch/$scenario.log")
}

run_deploy deploy-base 0 base
grep -Fq "image: \"$BUILT_ID\"" "$report/compose.scanned.yml"
grep -Fq "image: \"postgres@$POSTGRES_DIGEST\"" "$report/compose.scanned.yml"
grep -Eq 'compose\.scanned\.yml up -d --no-build --pull never$' "$STUB_LOG"
if grep -Eq 'codedefiner|https-portal|devtools' "$report/compose.scanned.yml"; then
	printf '%s\n' 'Unexpected service in the base deployment' >&2
	exit 1
fi

run_deploy deploy-geo 0 geo --migrate
grep -Fq "image: \"example.test:5000/portal@$POSTGRES_DIGEST\"" "$report/compose.scanned.yml"
grep -Fq "image: \"implem/pleasanter@$SINGLE_DIGEST\"" "$report/compose.scanned.yml"
expected_launch=$'up -d --wait --no-build --pull never --no-deps postgres-db\nrun --rm -T --no-deps --pull never codedefiner _rds /y /l ja /z Asia/Tokyo\nup -d --no-build --pull never'
[[ $(sed -n 's/.*compose\.scanned\.yml \(\(up\|run\) .*\)$/\1/p' "$STUB_LOG") == "$expected_launch" ]]

for scenario in deploy-critical deploy-high deploy-drift db; do
	run_deploy "$scenario" 1 https --migrate
	[[ -s $report/summary.md ]]
	if grep -Eq '^compose .* (up|run) ' "$STUB_LOG"; then
		printf '%s: deployment commands ran despite a failed preflight\n' "$scenario" >&2
		exit 1
	fi
done

(
	exec 8>"$scratch/deploy-repo/.ai-work/deploy.lock"
	flock -n 8
	run_deploy deploy-busy 1 base --migrate
	if grep -Eq '^compose .* (up|run) ' "$STUB_LOG"; then
		printf '%s\n' 'Deployment commands ran while another deployment held the lock' >&2
		exit 1
	fi
)

run_deploy deploy-migration-error 1 base --migrate
grep -Eq 'compose\.scanned\.yml run --rm -T --no-deps --pull never codedefiner ' "$STUB_LOG"
if grep -Eq 'compose\.scanned\.yml up -d --no-build --pull never$' "$STUB_LOG"; then
	printf '%s\n' 'Services started after migration failed' >&2
	exit 1
fi

echo 'Security monitoring checks passed'
