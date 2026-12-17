#! /usr/bin/env bash

# Exercise engine selection and all three adapters without touching a service.
set -euo pipefail
cd "$( dirname "${0}" )/.."
unset VERBOSE DEBUG TRACE DOCKER_CONTEXT CONTAINER_DEBUG CONTAINER_BUILDER_DEBUG
unset CONTAINER_BUILDER_CPUS CONTAINER_BUILDER_MEMORY
# shellcheck source=common/container-engine-helpers.sh
. ./common/container-engine-helpers.sh
scratch="$( mktemp -d "${TMPDIR:-/tmp}/gentoo-engine.XXXXXXXX" )"
trap 'rm -rf "${scratch}"' EXIT

nproc() { echo 4; }
uname() { case "${1}" in -s) echo Darwin ;; -m) echo arm64 ;; esac; }
image='[{"configuration":{"name":"localhost/test:latest","descriptor":{"digest":"sha256:abc"}}}]'
version=1.8.0
engine=container
scenario=normal
container_engine_run() {
	shift
	printf '%s\n' "${*}" >>"${scratch}/calls"
	if [[ "${engine}" != container && "${1}" == image &&
			( "${2}" == list || "${2}" == ls ) ]]; then
		if [[ "${scenario}" == failed ]]; then
			echo 'I/O failure' >&2
			return 42
		fi
		if [[ "${*}" == *--format* ]]; then
			echo abc
		else
			if [[ "${*}" != *--noheading* ]]; then
				echo 'REPOSITORY TAG IMAGE ID'
			fi
			[[ "${scenario}" == missing ]] || echo 'localhost/test latest abc'
		fi
		return 0
	fi
	case "${*}" in
		--version)
			case "${engine}" in
				container) echo "container CLI version ${version}" ;;
				docker) echo 'Docker version 27.0.0' ;;
				podman) echo 'podman version 5.0.0' ;;
			esac ;;
		'version --format '*) echo '27.0.0|1.46|27.0.0|1.46' ;;
		'system info --format '*) echo 'runc|1.2.0' ;;
		'system status'|'system info'|stop*|export*) : ;;
		'builder status --quiet') [[ "${scenario}" == empty ]] || echo buildkit ;;
		'system property list --format json')
			[[ -z "${CONTAINER_DEBUG:-}" ]] || return 3
			case "${scenario}" in
				debug-on) echo '{"build":{"debug":true}}' ;;
				debug-unknown) echo '{}' ;;
				debug-string) echo '{"build":{"debug":"false"}}' ;;
				debug-failed) echo '{"build":{"debug":false}}'; return 42 ;;
				*) echo '{"build":{"debug":false}}' ;;
			esac ;;
		'image build --help'|'container commit --help') echo '--platform --squash' ;;
		'image inspect '*)
			if [[ "${engine}" != container ]]; then
				echo 2026-01-01
				return
			fi
			case "${scenario}" in
				missing) echo "Error: image not found: ${3}" >&2; return 1 ;;
				debug-missing|mixed|wrong-ref|partial-missing|bad-status)
					local suffix=''
					[[ "${scenario}" != wrong-ref ]] || suffix='-other'
					echo 'DEBUG: inspecting image' >&2
					echo '2026-12-17T12:34:56.789Z inspecting image' >&2
					printf >&2 'Error: notFound: "image not found: %s"\n' \
						"${3}${suffix}"
					[[ "${scenario}" != mixed ]] || echo 'Error: I/O failure' >&2
					[[ "${scenario}" != partial-missing ]] || echo "${image}"
					[[ "${scenario}" != bad-status ]] || return 42
					return 1 ;;
				invalid) echo '[]' ;;
				failed) echo "${image}"; echo 'I/O failure' >&2; return 42 ;;
				*) echo "${image}" ;;
			esac ;;
		'image list '*)
			case "${scenario}" in
				partial) echo 'warning: skipping unreadable image' >&2 ;;
				failed) echo "${image}"; echo 'I/O failure' >&2; return 42 ;;
				blank) return 0 ;;
				invalid) echo '[{}]'; return 0 ;;
				noimages) echo '[]'; return 0 ;;
			esac
			if [[ "${*}" == *'--format table'* ]]; then
				printf 'NAME TAG DIGEST\nlocalhost/test latest abc\n'
			else
				echo "${image}"
			fi ;;
		'list '*)
			case "${*}" in
				*--quiet*) printf 'example\nother\n' ;;
				*'--format table'*) printf 'ID IMAGE\nexample alpine\nother example\n' ;;
				*) echo '[{"configuration":{"id":"example"}}]' ;;
			esac
			[[ "${scenario}" != failed ]] || return 42 ;;
		'build '*)
			[[ -z "${CONTAINER_DEBUG:-}" ]] || return 3
			if [[ "${scenario}" == colors ]]; then
				[[ "${NO_COLOR:-}" == 1 && "${BUILDKIT_COLORS:-}" == 'run=blue' ]] || return 4
			fi
			echo "${*}" ;;
		*) echo >&2 "Unexpected command: ${*}"; return 99 ;;
	esac
}

# shellcheck disable=SC2034
probe() (
	_CONTAINER_ENGINE_RESOLVED_TYPE="${engine}"
	_CONTAINER_ENGINE_RESOLVED_PATH=/bin/sh
	PODMAN_MACOS_MIN_VERSION=4.0.3 PODMAN_MIN_VERSION=3.4.4
	DOCKER_HOST=unix:///fixture DOCKER_MIN_VERSION=18.06.0 DOCKER_MIN_API_VERSION=1.38
	env_name=env stage3_name=stage3 init_name=init base_name=base build_name=build
	VERBOSE=1
	# shellcheck source=common/container-engine.sh
	. ./common/container-engine.sh
	printf '%s %s %s\n' "${_container_engine}" "${_apple_list_labels}" "${_apple_build_debug_config}"
)
for version in 1.4.1 1.6.1 1.7.1 1.8.0; do
	labels=0
	if [[ "${version}" == 1.8.0 ]]; then labels=1; fi
	[[ "$( probe 2>"${scratch}/log" )" == "container ${labels} ${labels}" ]]
	grep -q 'image stage 5' "${scratch}/log"
done
for scenario in failed invalid; do
	probe >/dev/null 2>"${scratch}/log"
	grep -q 'image stage 0' "${scratch}/log"
done
scenario=empty
if probe 2>"${scratch}/log"; then exit 1; fi
grep -q 'builder is not running' "${scratch}/log"
scenario=normal
for engine in docker podman; do
	[[ "$( probe 2>"${scratch}/log" )" == "${engine} 0 0" ]]
	grep -q 'image stage 5' "${scratch}/log"
done
echo 'PASS: Apple, Docker and Podman availability and stage scoring'

reject() {
	local expected="${1}" status=0
	shift
	"${@}" >"${scratch}/out" 2>"${scratch}/err" || status=${?}
	[[ "${status}" == "${expected}" && ! -s "${scratch}/out" ]]
}

# Exercise the actual docker() selected by run.sh, not just the engine probe.
# shellcheck disable=SC2034 # IMAGE is read by common/run.sh.
_command=fixture IMAGE=none
for engine in docker podman; do
	(
		_container_engine="${engine}"
		# shellcheck source=common/run.sh
		. ./common/run.sh >/dev/null
		set +o pipefail
		[[ "$( docker image list --noheading )" == 'localhost/test latest abc' ]]
		[[ "$( docker image ls --noheading --format '{{.ID}}' )" == abc ]]
		[[ "$( image_lookup localhost/test:latest )" == 'localhost/test latest abc' ]]
		if [[ "${engine}" == docker ]]; then
			grep -Fxq 'image ls localhost/test:latest' "${scratch}/calls"
		else
			grep -Fxq 'image ls --noheading localhost/test:latest' "${scratch}/calls"
		fi
		scenario=missing
		row="$( image_lookup localhost/test:latest )"
		[[ -z "${row}" ]]
		scenario=failed
		reject 42 docker image ls --noheading
		grep -Fq 'I/O failure' "${scratch}/err"
		reject 42 docker image list --noheading --format '{{.ID}}'
		reject 42 image_lookup localhost/test:latest
		grep -Fq 'I/O failure' "${scratch}/err"
	)
done
echo 'PASS: Docker and Podman list output, header handling and failures'

engine=container
# shellcheck disable=SC2034
_container_engine=container docker_arch=arm64
# shellcheck source=common/run.sh
. ./common/run.sh >/dev/null
for scenario in failed partial; do
	rc=1
	if [[ "${scenario}" == failed ]]; then rc=42; fi
	reject "${rc}" docker image ls --noheading
	reject "${rc}" docker --debug image ls --noheading
	reject "${rc}" docker image list --format json
	reject "${rc}" docker image list --quiet localhost/test
	reject "${rc}" docker image prune -f
	grep -Eq 'skipping unreadable image|I/O failure' "${scratch}/err"
	reject "${rc}" _docker_prune
done
if grep -Eq '^(image prune|container rm|container stop)' "${scratch}/calls"; then exit 1; fi
scenario=failed
reject 42 image_lookup localhost/test
grep -Fq 'I/O failure' "${scratch}/err"
if ( image_is_present localhost/test || exit 9 ) 2>/dev/null; then
	exit 1
else
	[[ ${?} == 1 ]]
fi
reject 42 docker ps --format '{{.Names}}'
if ( set +o pipefail; apple_snapshot_container example result /dev/null source ) \
		>/dev/null 2>&1; then
	exit 1
fi
if grep -q '^build ' "${scratch}/calls"; then exit 1; fi
scenario=missing
row="$( image_lookup localhost/test )"
[[ -z "${row}" ]]
if image_is_present localhost/test; then exit 1; fi
(
	export CONTAINER_DEBUG=1
	scenario='debug-missing'
	row="$( image_lookup localhost/test 2>"${scratch}/err" )"
	[[ -z "${row}" ]]
	grep -Fq 'DEBUG: inspecting image' "${scratch}/err"
	reject 1 apple_image_inspect fixture localhost/test
	scenario=mixed
	reject 1 image_lookup localhost/test
	grep -Fq 'I/O failure' "${scratch}/err"
	scenario='wrong-ref'
	reject 1 image_lookup localhost/test
	scenario='partial-missing'
	reject 1 image_lookup localhost/test
	scenario='bad-status'
	reject 42 image_lookup localhost/test
)
scenario=blank
reject 1 docker image ls --format json
scenario=invalid
reject 1 docker image ls --format json
scenario=partial
reject 1 docker image list --format '{{.Digest}} {{.ID}}'
reject 1 docker image ls --quiet --filter dangling=true
scenario=noimages
[[ "$( docker image ls --format json )" == '[]' ]]
scenario=normal
[[ "$( docker image ls --noheading localhost/test )" == $'localhost/test\tlatest\tabc' ]]
[[ "$( docker image ls --quiet )" == sha256:abc ]]
[[ "$( docker image ls --format '{{.Repository}}-{{.Tag}}' )" == localhost/test-latest ]]
(
	image='[{"name":"registry:5000/test:latest","id":"abc"},
		{"name":"localhost/test","tag":"v1","descriptor":{"digest":"sha256:def"}},
		{"reference":"localhost/untagged","digest":"sha256:ghi"}]'
	[[ "$( docker image ls --noheading registry:5000/test )" == $'registry:5000/test\tlatest\tabc' ]]
	[[ "$( docker image ls --noheading localhost/test:v1 )" == $'localhost/test\tv1\tdef' ]]
	[[ "$( docker image ls --noheading localhost/untagged )" == $'localhost/untagged\t<none>\tghi' ]]
	[[ "$( docker image ls --format '{{.Digest}} {{.ID}}' )" == \
		$'\tabc\nsha256:def\tsha256:def\nsha256:ghi\tsha256:ghi' ]]
	[[ "$( docker image ls --quiet registry:5000/test )" == abc ]]
	docker image ls --format json --filter 'reference=localhost/*' |
		jq -e 'type == "array" and length == 2' >/dev/null
	[[ "$( docker image ls --format json missing )" == '[]' ]]
	reject 125 docker image ls --format '{{.Unsupported}}' localhost/test
	image='[{"name":"registry:5000/test@sha256:abc","digest":"sha256:abc"}]'
	[[ "$( docker image ls --noheading registry:5000/test )" == \
		$'registry:5000/test\t<none>\tabc' ]]
	image='[{"reference":"localhost/test:latest"}]'
	reject 1 docker image ls --quiet
)
[[ "$( docker ps --filter 'name=^example$' )" == $'ID IMAGE\nexample alpine' ]]
[[ "$( docker ps -q --filter 'name=^other$' )" == other ]]
[[ "$( docker ps --noheading --filter name=^oth --filter name=^exa )" == \
	$'example alpine\nother example' ]]
[[ "$( docker ps --format '{{.ID}}' --filter name=^ex --filter name=ple )" == example ]]
row="$( docker ps --noheading --filter name=absent )"
[[ -z "${row}" ]]
reject 125 docker ps --filter name=example --format json
reject 125 docker ps --filter status=running
_apple_list_labels=0
reject 125 docker ps --filter label=owner
# shellcheck disable=SC2034
_apple_list_labels=1
[[ "$( docker ps --format '{{.Names}}' --filter label=owner --filter=label=a=b )" == example ]]
grep -Fxq 'list --label owner --label a=b --format json' "${scratch}/calls"
echo 'PASS: complete inventories, query and prune failures, native label filters'

export CONTAINER_DEBUG=1
[[ "$( docker build . )" == 'build .' ]]
[[ "$( docker --debug build . )" == 'build .' ]]
[[ "$( docker build --debug . 2>"${scratch}/err" )" == 'build --debug .' ]]
grep -q 'unauthenticated' "${scratch}/err"
export CONTAINER_BUILDER_CPUS=6 CONTAINER_BUILDER_MEMORY=9G CONTAINER_BUILDER_DEBUG=0
[[ "$( docker build --cpus 8 -m 3G . )" == 'build --cpus 8 -m 3G .' ]]
[[ "$( docker image build . )" == 'build --cpus 6 --memory 9G .' ]]
(
	scenario='debug-on'
	_apple_build_debug_config=0
	[[ "$( docker build . )" == 'build --cpus 6 --memory 9G .' ]]
	_apple_build_debug_config=1
	reject 1 docker build .
	grep -q 'unauthenticated' "${scratch}/err"
	if apple_snapshot_container example result "${scratch}/snapshot" source >/dev/null; then
		exit 1
	fi
	grep -q 'Cannot disable builder debug' "${scratch}/snapshot"
	scenario='debug-unknown'
	reject 1 docker build .
	scenario='debug-string'
	reject 1 docker build .
	scenario='debug-failed'
	reject 42 docker build .
	scenario=colors
	export NO_COLOR=1 BUILDKIT_COLORS=run=blue
	[[ "$( docker build --memory 4G . )" == 'build --cpus 6 --memory 4G .' ]]
	apple_snapshot_container example result /dev/null source |
		grep 'build --cpus 6 --memory 9G --file ' >/dev/null
)
CONTAINER_BUILDER_DEBUG=1
[[ "$( docker build . 2>"${scratch}/err" )" == 'build --debug --cpus 6 --memory 9G .' ]]
grep -q 'unauthenticated' "${scratch}/err"
# shellcheck disable=SC2016
[[ "$( apple_dockerfile_escape '${PACKAGE} on "${HOST}" \root' )" == \
	'\${PACKAGE} on \"\${HOST}\" \\root' ]]
apple_snapshot_container example result /dev/null source 2>&1 |
	grep 'build --debug --cpus 6 --memory 9G --file .*--platform linux/arm64' >/dev/null
CONTAINER_BUILDER_DEBUG=invalid
reject 2 docker build .
echo 'PASS: build and snapshot options, debug opt-in'

# Extract only these functions. No launchctl, signals or live clean calls.
helper() {
	sed -n "/^${1}() /,/^[})]$/p" tools/apple-container.sh
}
{
	sed -n '/^service_plugins=/{p;n;p;}' tools/apple-container.sh
	helper container_service_pids | sed 's|/bin/ps -axww -o uid=,pid=,comm=|cat|'
	helper clean_container
	helper start_builder_once
	helper version_at_least
	helper checked_container_version
} >"${scratch}/helpers"
# shellcheck disable=SC1090
. "${scratch}/helpers"
(
	warn() { printf '%s\n' "${*}" >&2; }
	die() { warn "${@}"; exit 1; }
	# shellcheck disable=SC2034
	container_binary=fixture
	reject 1 checked_container_version 'another CLI version 1.8.0'
	reject 1 checked_container_version 'container CLI version 1.4.0'
	# Simulate a future review without claiming that release ran locally.
	# shellcheck disable=SC2034
	APPLE_CONTAINER_LAST_REVIEWED_VERSION='1.9.0'
	checked_container_version 'container CLI version 1.9.0' 2>"${scratch}/err"
	grep -Fq 'source-reviewed but not runtime-validated' "${scratch}/err"
	checked_container_version 'container CLI version 1.10.0' 2>"${scratch}/err"
	grep -Fq 'newer than the latest source-reviewed release' "${scratch}/err"
) >/dev/null
echo 'PASS: Apple CLI identity, minimum, reviewed-only and unreviewed versions'
(
	# Exercise the environment stage without invoking host setup or a build.
	# shellcheck disable=SC2034
	for _container_engine in container docker podman; do
		build_args=()
		cppflags='' cflags='-O3 -pipe' cxxflags="${cflags}"
		fflags='-O2' fcflags="${fflags}" ldflags='-Wl,-O1' flflags="${ldflags}"
		cgo_cppflags='' cgo_cflags='' cgo_cxxflags="${cxxflags}"
		cgo_fflags="${fflags}" cgo_ldflags="${ldflags}" goflags='' rustflags=''
		# shellcheck disable=SC1090
		. <(sed -n '/^[[:space:]]*append_env_flag() {/,/unset -f append_env_flag/p' \
			gentoo-init.docker)
		expected=( CPPFLAGS= 'CFLAGS=-O3 -pipe' FFLAGS=-O2 FCFLAGS=-O2
			'LDFLAGS=-Wl,-O1' CGO_CFLAGS= GOFLAGS= RUSTFLAGS= )
		if [[ "${_container_engine}" != container ]]; then
			expected+=( 'CXXFLAGS=-O3 -pipe' 'FLFLAGS=-Wl,-O1' CGO_CPPFLAGS=
				'CGO_CXXFLAGS=-O3 -pipe' CGO_FFLAGS=-O2 'CGO_LDFLAGS=-Wl,-O1' )
		fi
		[[ ${#build_args[@]} -eq $(( 2 * ${#expected[@]} )) ]]
		for flag in "${expected[@]}"; do
			grep -Fxq -- "${flag}" < <(printf '%s\n' "${build_args[@]}")
		done
	done
)
echo 'PASS: Apple flag inheritance, explicit overrides and other engine arguments'
# shellcheck disable=SC2034
current_uid=501
prefix='/custom path/libexec/container/plugins'
pids="$( container_service_pids <<EOF
501 100 ${prefix}/cluster-hoststore/bin/cluster-hoststore
501 101 ${prefix}/container-core-clusters/bin/container-core-clusters
502 102 ${prefix}/cluster-hoststore/bin/cluster-hoststore
501 103 ${prefix}/other/bin/cluster-hoststore
501 104 ${prefix}/cluster-hoststore/bin/cluster-hoststore-extra
501 105 /bin/container-apiserver-test
EOF
)"
[[ "${pids}" == $'100\n101' ]]
sleep() { :; }
container_cli() {
	echo attempt >>"${scratch}/attempts"
	if [[ "${scenario}" == busy && $( wc -l <"${scratch}/attempts" ) -eq 2 ]]; then return 0; fi
	if [[ "${scenario}" == mixed ]]; then echo 'permission denied' >&2; fi
	echo 'Error: clean already in progress' >&2
	return 7
}
for scenario in busy mixed persistent; do
	: >"${scratch}/attempts"
	case "${scenario}" in
		busy) clean_container fixture 2>/dev/null; attempts=2 ;;
		mixed) reject 7 clean_container fixture; attempts=1 ;;
		persistent) reject 7 clean_container fixture; attempts=3 ;;
	esac
	[[ $( wc -l <"${scratch}/attempts" ) -eq ${attempts} ]]
done
run_with_timeout() { shift 2; echo "${*}"; }
builder_is_running() { return 0; }
# shellcheck disable=SC2034
start_timeout=30 builder_cpus='' builder_memory=''
[[ "$( start_builder_once )" == 'container_cli builder start' ]]
# shellcheck disable=SC2034
builder_cpus=6 builder_memory=9G
[[ "$( start_builder_once )" == 'container_cli builder start --cpus 6 --memory 9G' ]]
echo 'PASS: service identities, bounded clean contention and builder start'
