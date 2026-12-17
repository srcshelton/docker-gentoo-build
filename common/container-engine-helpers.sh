#! /bin/sh

# Shared by engine selection and the lifecycle/diagnostic CLI. Source
# review alone must never advance the live qualification boundary.
# shellcheck disable=SC2034
APPLE_CONTAINER_MIN_VERSION='1.4.1'
# shellcheck disable=SC2034
APPLE_CONTAINER_SECURITY_VERSION='1.8.0'
# shellcheck disable=SC2034
APPLE_CONTAINER_BUILD_DEBUG_VERSION='1.8.0'
# shellcheck disable=SC2034
APPLE_CONTAINER_LAST_REVIEWED_VERSION='1.8.0'
# shellcheck disable=SC2034
APPLE_CONTAINER_LAST_VALIDATED_VERSION='1.8.0'

# Preserve the script's diagnostic stream so VERBOSE output remains visible
# when an individual probe deliberately suppresses the engine's stderr.
if [ -n "${VERBOSE:-}" ]; then
	exec 3>&2
fi

container_engine_run() {
	[ $(( ${#} )) -gt 0 ] || return 2

	if [ -n "${VERBOSE:-}" ]; then
		printf >&3 'VERBOSE: Container engine command:'
		for _container_engine_arg in "${@}"; do
			printf >&3 " '"
			printf '%s' "${_container_engine_arg}" |
				sed >&3 "s/'/'\"'\"'/g"
			printf >&3 "'"
		done
		printf >&3 '\n'
		unset _container_engine_arg
		command "${@}" 3>&-
	else
		command "${@}"
	fi
}

# Keep optional lookups distinct from failed inspections. Never pass partial
# output on to jq, even when the caller has no pipefail (POSIX sh).
apple_image_inspect() (
	[ -n "${1:-}" ] && [ -n "${2:-}" ] || exit 2
	# Keep shell traces out of the CLI diagnostic used to detect absence.
	set +x
	inspect_err="$( mktemp "${TMPDIR:-"/tmp"}/gentoo-inspect.XXXXXXXX" )" || exit 1
	trap 'rm -f "${inspect_err}"' 0
	if inspect_data="$( container_engine_run "${1}" image inspect "${2}" 2>"${inspect_err}" )"; then
		cat "${inspect_err}" >&2 || exit 1
	else
		inspect_status=${?}
		if [ "${3:-}" = 'optional' ] && [ -z "${inspect_data}" ] &&
				[ $(( inspect_status )) -eq 1 ]; then
			# Match exactly one missing reference. Debug logging can add
			# timestamped lines; any other diagnostic still fails the lookup.
			if awk -v ref="${2}" -v debug="${CONTAINER_DEBUG:-}" '
				$0 == "Error: image not found: " ref ||
				$0 == "Error: notFound: \"image not found: " ref "\"" {
					missing++
					next
				}
				/^DEBUG: / ||
				(debug != "" && /^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]+[.][0-9]+Z /) {
					if (tolower($0) ~ /error:|skipping unreadable image/) bad = 1
					logs = logs $0 "\n"
					next
				}
				NF { bad = 1 }
				END {
					if (bad || missing != 1) exit 1
					printf "%s", logs
				}
			' "${inspect_err}" >&2; then
				exit 0
			fi
		fi
		cat "${inspect_err}" >&2
		exit ${inspect_status}
	fi
	printf '%s\n' "${inspect_data}" | jq -es '
		if length == 1 and (.[0] | type == "array" and length == 1)
			and (.[0][0] | (.configuration.descriptor.digest // .index.digest //
				.descriptor.digest // .digest // .id // .variants[0].descriptor.digest //
				.variants[0].digest) | type == "string" and length > 0)
		then .[0] else error("Invalid Apple image inspection") end'
)

# For scripts which would otherwise rebuild on *any* failed inspect.
# Only absence should reach their missing-image branch.
image_is_present() {
	[ -n "${1:-}" ] && [ -n "${_command:-}" ] || return 2
	if [ "${_container_engine:-}" != 'container' ]; then
		container_engine_run "${_command}" image inspect "${1}" >/dev/null 2>&1
		return ${?}
	fi
	if ! present_image="$( apple_image_inspect "${_command}" "${1}" optional )"; then
		printf >&2 "FATAL: Cannot inspect image '%s'\n" "${1}"
		exit 1
	fi
	if [ -z "${present_image}" ]; then
		unset present_image
		return 1
	fi
	unset present_image
	return 0
}

apple_builder_debug() {
	case "${CONTAINER_BUILDER_DEBUG:-0}" in
		'1'|'true'|'yes'|'on') printf '1\n' ;;
		'0'|'false'|'no'|'off') printf '0\n' ;;
		*)
			printf >&2 'Invalid CONTAINER_BUILDER_DEBUG; use 1 or 0\n'
			return 2 ;;
	esac
}

# Since 1.8 Apple ORs --debug with [build].debug. An explicit opt-out
# cannot be honoured by dropping the flag alone. Never rewrite user TOML.
apple_builder_check_debug_off() (
	[ -n "${1:-}" ] || exit 2
	properties="$( container_engine_run "${1}" system property list --format json )" ||
		exit ${?}
	if command -v jq >/dev/null 2>&1; then
		configured="$( printf '%s\n' "${properties}" |
			jq -c '.build.debug' )" || exit 1
	else
		# The standalone lifecycle helper does not require jq.
		configured="$( printf '%s\n' "${properties}" |
			/usr/bin/plutil -extract build.debug raw -expect bool -o - - )" || exit 1
	fi
	case "${configured}" in
		'false') exit 0 ;;
		'true')
			apple_builder_warning
			printf >&2 '%s\n' 'Cannot disable builder debug while [build].debug is true in Apple configuration.'
			;;
		*) printf >&2 '%s\n' 'Cannot verify the Apple builder debug setting.' ;;
	esac
	exit 1
)

apple_builder_warning() {
	printf >&2 '%s\n' \
		'WARN: Builder debug enables unauthenticated profiling and debug endpoints.' \
		'WARN: Changing builder settings can interrupt builds and discard the builder cache.'
}

container_engine_help() {
	cat <<'EOF'

Environment:
  CONTAINER_ENGINE  Select 'auto', 'container', 'podman', 'docker',
                    or an exact executable path (default: 'auto')
  VERBOSE           Show engine selection and every container-engine command
  TRACE             Enable shell execution tracing when non-empty
EOF
}

container_engine_configure_tmpdir() {
	cet_base=''
	cet_graphroot="${1:-}"
	cet_explicit="${PODMAN_TMPDIR:-}"
	cet_previous="${TMPDIR:-${TMP:-/tmp}}"
	cet_base="${cet_explicit:-${cet_graphroot}}"

	if [ -z "${cet_base}" ]; then
		printf >&2 'FATAL: Cannot determine container-engine temporary directory\n'
		unset cet_base cet_explicit cet_graphroot cet_previous
		return 1
	fi
	cet_tmp="${cet_base%/}/tmp"
	if mkdir -p "${cet_tmp}" 2>/dev/null && [ -w "${cet_tmp}" ]; then
		TMPDIR="${cet_tmp}"
		TMP="${cet_tmp}"
		export TMPDIR TMP
		unset cet_base cet_explicit cet_graphroot cet_previous cet_tmp
		return 0
	fi

	if [ -n "${cet_explicit}" ]; then
		printf >&2 "FATAL: PODMAN_TMPDIR temporary directory '%s' is not writable\n" \
			"${cet_tmp}"
		unset cet_base cet_explicit cet_graphroot cet_previous cet_tmp
		return 1
	fi

	printf >&2 "WARN:  Container-engine storage temporary directory '%s' is not writable; retaining '%s'\n" \
		"${cet_tmp}" "${cet_previous}"
	unset cet_base cet_explicit cet_graphroot cet_previous cet_tmp
	return 0
}

# vi: set colorcolumn=80 syntax=sh sw=4 ts=4:
