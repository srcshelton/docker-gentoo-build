#! /bin/sh
# shellcheck disable=SC2030,SC2031

# entrypoint.sh

set -eu

# shellcheck disable=SC2034
debug=${DEBUG:-}
# shellcheck disable=SC2034
trace=${TRACE:-}

DEFAULT_JOBS="${DEFAULT_JOBS:-"__JOBS__"}"
DEFAULT_MAXLOAD="${DEFAULT_MAXLOAD:-"__MAXLOAD__"}"
DEFAULT_PROFILE="${DEFAULT_PROFILE:-"__PROFILE__"}"
stage3_flags_file="${stage3_flags_file:-"__FLAGSFILE__"}"
environment_file="${environment_file:-"__ENVFILE__"}"
environment_filter="${environment_filter:-"__ENVFILTER__"}"

# N.B. If multiple python_default_targets are required, the primary version
#      must be listed *first*:
python_default_targets='python3_14'
stage3_flags=''
os_headers_arch_flags='raspberrypi rockchip'

export arch="${ARCH}"
unset -v ARCH

# A restored PKGDIR generation is mounted read-only at a parallel path.  Keep
# the writable generation as Portage's PKGDIR and expose only the matching seed
# namespace as a file:// binary host while each build stage is active.
pkgdir_generation_root="${PKGDIR%/}"
pkgdir_seed_root=''
case "${pkgdir_generation_root}" in
	/var/cache/portage/pkg/*)
		pkgdir_seed_candidate="/var/cache/portage/pkg-seed/${pkgdir_generation_root#"/var/cache/portage/pkg/"}"
		if [ -d "${pkgdir_seed_candidate}" ]; then
			pkgdir_seed_root="${pkgdir_seed_candidate}"
		fi
		unset pkgdir_seed_candidate
		;;
esac
pkgdir_seed_binhost=''
if [ "${PORTAGE_BINHOST+x}" = x ]; then
	pkgdir_seed_original_binhost_set=1
	pkgdir_seed_original_binhost="${PORTAGE_BINHOST}"
else
	pkgdir_seed_original_binhost_set=0
	pkgdir_seed_original_binhost=''
fi

# Keep the Portage snapshots shell-private: exporting a snapshot would feed its
# values back into the next Portage query.  Query the complete allowlist in one
# portageq process because Portage initialisation is expensive on NFS-backed
# roots, then cache one coherent snapshot for '/' and one for the active target
# tuple.
portage_envvar_keys='ABI DEFAULT_ABI ACCEPT_KEYWORDS ACCEPT_LICENSE CFLAGS CXXFLAGS CPPFLAGS CGO_CPPFLAGS CGO_CFLAGS CGO_CXXFLAGS FFLAGS FCFLAGS CGO_FFLAGS LDFLAGS CGO_LDFLAGS FLFLAGS GOFLAGS RUSTFLAGS FEATURES USE PYTHON_SINGLE_TARGET PYTHON_TARGETS ROOT SYSROOT PORTAGE_CONFIGROOT MAKEOPTS EMERGE_DEFAULT_OPTS DISTDIR PKGDIR PORTAGE_TMPDIR PORTAGE_LOGDIR'
unset portage_env_cache_root portage_env_cache_target \
	portage_env_cache_root_dirty portage_env_cache_target_dirty \
	portage_env_cache_root_ROOT portage_env_cache_root_SYSROOT \
	portage_env_cache_root_PORTAGE_CONFIGROOT \
	portage_env_cache_target_ROOT portage_env_cache_target_SYSROOT \
	portage_env_cache_target_PORTAGE_CONFIGROOT
portage_env_cache_root=''
portage_env_cache_target=''
portage_env_cache_root_dirty=1
portage_env_cache_target_dirty=1
portage_env_cache_root_ROOT=''
portage_env_cache_root_SYSROOT=''
portage_env_cache_root_PORTAGE_CONFIGROOT=''
portage_env_cache_target_ROOT=''
portage_env_cache_target_SYSROOT=''
portage_env_cache_target_PORTAGE_CONFIGROOT=''

output() {
	# Use in place of 'echo' (or 'printf'?) to explicitly indicate that
	# arguments are intended to provide end-user information...
	if echo "${1:-}" | grep -Fq -- '%'; then
		# Assume we've got a printf()-formatted string
		# shellcheck disable=SC2059
		printf "${@}"
	else
		printf "%b\n" "$*"
	fi
}  # output

# See https://www.etalabs.net/sh_tricks.html
echo() {
	# Internal usage to pipe data between processes...
	printf '%s\n' "$*"
}  # echo

die() {
	output >&2 'FATAL: %s\n' "${*:-"Unknown error"}"
	exit 1
}  # die

error() {
	if [ -z "${*:-}" ]; then
		output >&2
	else
		output >&2 'ERROR:  %s\n' "${*}"
	fi
}  # error

warn() {
	if [ -z "${*:-}" ]; then
		output >&2
	else
		output >&2 'WARN:  %s\n' "${*}"
	fi
}  # warn

info() {
	if [ -z "${*:-}" ]; then
		output
	else
		output 'INFO:  %s\n' "${*}"
	fi
}  # info

print() {
	if [ -n "${debug:-}" ]; then
		if [ -z "${*:-}" ]; then
			output >&2
		else
			output >&2 'DEBUG: %s\n' "${*}"
		fi
	fi
}  # print


check() {
	#inherit ROOT
	check_rc="${1:-}" ; shift

	# Check that a given check_pkg (with build result code $check_rc) is
	# actually installed...
	#
	[ -n "${check_rc:-}" ] || return 1

	check_arg='' check_pkg='' check_fallback=''
	check_op='die'

	if [ $(( check_rc )) -eq 0 ]; then
		# Process first package of list only...
		#
		for check_arg in "${@}"; do
			case "${check_arg}" in
				-*)	continue ;;
				*'*'*)
					[ -n "${check_fallback:-}" ] ||
						check_fallback="${check_arg}"
					;;
				*)	check_pkg="${check_arg}" ; break ;;
			esac
		done
		if [ -z "${check_pkg:-}" ]; then
			check_pkg="${check_fallback:-}"
			check_op='warn'
		fi
		check_pkg="$( echo "${check_pkg}" | sed -r 's/^[^a-z]+([a-z])/\1/' )"
		if echo "${check_pkg}" | grep -Fq -- '/'; then
			if ! ls -1d \
					"${ROOT:-}/var/db/pkg/${check_pkg%"::"*}"* >/dev/null 2>&1
			then
				${check_op:-"die"} "emerge indicated success but package" \
					"'${check_pkg%"::"*}' does not appear to be installed"
			fi
		else
			if ! ls -1d \
					"${ROOT:-}/var/db/pkg"/*/"${check_pkg%"::"*}"* \
						>/dev/null 2>&1
			then
				${check_op:-"die"} "emerge indicated success but package" \
					"'${check_pkg%"::"*}' does not appear to be installed"
			fi
		fi
	fi

	unset check_pkg check_arg

	# shellcheck disable=SC2086
	return ${check_rc}
}  # check

validate_pkgdir_metadata() {
	vpm_actual='' vpm_arch='' vpm_expected='' vpm_legacy='' vpm_rc=0
	vpm_tmp=''

	# inherit PKGDIR ARCH arch CHOST GENTOO_PROFILE _TARGET_CPU
	#         _TARGET_COMPILER_FAMILY _TARGET_CPU_CFLAGS
	#         _TARGET_CPU_RUSTFLAGS

	if [ -z "${PKGDIR:-}" ]; then
		warn "'PKGDIR' not set when validate_pkgdir_metadata called"
		unset vpm_tmp vpm_rc vpm_legacy vpm_expected vpm_arch vpm_actual
		return 0
	fi
	if ! [ -s "${PKGDIR}/.metadata" ]; then
		unset vpm_tmp vpm_rc vpm_legacy vpm_expected vpm_arch vpm_actual
		return 0
	fi

	vpm_arch="${ARCH:-"${arch:-}"}"
	if [ -z "${vpm_arch}" ] && [ -n "${GENTOO_PROFILE:-}" ]; then
		vpm_arch="$( printf '%s\n' "${GENTOO_PROFILE}" | cut -d/ -f3 )"
	fi
	vpm_expected="$( # <- Syntax
		printf '%s\n' \
			'CACHE_SCHEMA=3' \
			'TARGET_OS=linux' \
			"ARCH=${vpm_arch}" \
			"CHOST=${CHOST:-}" \
			"COMPILER=${_TARGET_COMPILER_FAMILY:-gcc}" \
			"CPU=${_TARGET_CPU:-}" \
			"CC_TARGET_OPTS=${_TARGET_CPU_CFLAGS:-}" \
			"RUST_TARGET_OPTS=${_TARGET_CPU_RUSTFLAGS:-}"
	)"
	vpm_actual="$( cat "${PKGDIR}/.metadata" )"

	# Older stage namespaces recorded only the deterministic architecture and
	# CPU name.  Upgrade that exact legacy identity in place; packages do not
	# need to be discarded when both values still match the active target.
	vpm_legacy="$( # <- Syntax
		printf '%s\n' \
			"ARCH=${vpm_arch}" \
			"CPU=${_TARGET_CPU:-}"
	)"
	if [ "${vpm_actual}" = "${vpm_legacy}" ]; then
		if vpm_tmp="$( mktemp "${PKGDIR}/.metadata.tmp.XXXXXX" )" &&
				printf '%s\n' "${vpm_expected}" >"${vpm_tmp}" &&
				mv -f -- "${vpm_tmp}" "${PKGDIR}/.metadata"
		then
			vpm_actual="${vpm_expected}"
			vpm_tmp=''
			info "Upgraded matching legacy PKGDIR metadata to schema 3 in" \
				"'${PKGDIR}/.metadata'; existing packages were retained"
		else
			[ -z "${vpm_tmp}" ] || rm -f -- "${vpm_tmp}"
			error "Legacy PKGDIR metadata matches the active target, but" \
				"'${PKGDIR}/.metadata' could not be upgraded"
			error "Make this PKGDIR directory writable and retry; its cached" \
				'packages do not need to be removed'
			vpm_rc=1
		fi
	fi

	if [ "${vpm_actual}" = "${vpm_expected}" ]; then
		print "PKGDIR metadata in '${PKGDIR}/.metadata' matches the active" \
			'compiler target'
	elif [ $(( vpm_rc )) -eq 0 ]; then
		error "PKGDIR metadata in '${PKGDIR}/.metadata' is incompatible" \
			'with the active compiler target'
		output >&2 '--- recorded PKGDIR metadata'
		output >&2 '+++ required PKGDIR metadata'
		printf >&2 '%s\n' "${vpm_actual}" '---' "${vpm_expected}"
		error "Use a separate GENTOO_PKGHOST (with the default PKGDIR) or" \
			'PKGDIR for this target, or move aside only this cache subtree:'
		error "  ${PKGDIR}"
		error 'The shared parent package cache does not need to be removed'
		vpm_rc=1
	fi

	unset vpm_tmp vpm_legacy vpm_expected vpm_arch vpm_actual

	if [ $(( vpm_rc )) -ne 0 ]; then
		unset vpm_rc
		return 1
	else
		unset vpm_rc
		return 0
	fi
}  # validate_pkgdir_metadata

restore_pkgdir_seed_environment() {
	pkgdir_seed_binhost=''
	if [ $(( pkgdir_seed_original_binhost_set )) -eq 1 ]; then
		PORTAGE_BINHOST="${pkgdir_seed_original_binhost}"
		export PORTAGE_BINHOST
	else
		unset PORTAGE_BINHOST
	fi
}  # restore_pkgdir_seed_environment

configure_pkgdir_seed() {
	cps_relative='' cps_seed=''
	restore_pkgdir_seed_environment

	if [ -z "${pkgdir_seed_root:-}" ]; then
		unset cps_seed cps_relative
		return 0
	fi
	case "${PKGDIR%/}/" in
		"${pkgdir_generation_root%/}/"*)
			cps_relative="${PKGDIR%/}"
			cps_relative="${cps_relative#"${pkgdir_generation_root%/}"}"
			;;
		*)
			warn "PKGDIR '${PKGDIR}' is outside writable generation root" \
				"'${pkgdir_generation_root}'; not using the restored seed"
			unset cps_seed cps_relative
			return 0
			;;
	esac

	cps_seed="${pkgdir_seed_root%/}${cps_relative}"
	if [ -s "${cps_seed}/Packages" ]; then
		pkgdir_seed_binhost="file://${cps_seed}"
		PORTAGE_BINHOST="${pkgdir_seed_binhost}${pkgdir_seed_original_binhost:+ ${pkgdir_seed_original_binhost}}"
		export PORTAGE_BINHOST
		info "Using read-only binary-package generation '${cps_seed}' for" \
			"writable PKGDIR '${PKGDIR}'"
	else
		info "No matching package index in read-only generation" \
			"'${cps_seed}'; this PKGDIR namespace will build without it"
	fi

	unset cps_seed cps_relative
}  # configure_pkgdir_seed

portage_can_write_directory() {
	# shellcheck disable=SC2016 # Expanded by the child shell.
	runuser -u portage -- /bin/sh -c '
			probe="$( mktemp "${1%/}/.portage-write-test.XXXXXXXX" )" || exit 1
			rm -f "${probe}"
		' sh "${1}" >/dev/null 2>&1
}  # portage_can_write_directory

get_stage3() {
	# Extract a given list of get_values from the saved stage3 data...
	#
	get_arg='' get_type='' get_cache=0 get_values=0

	for get_arg in "${@:-}"; do
		case "${get_arg}" in
			--cache|--cache-only|-c)
				get_cache=1 ;;
			--values|--values-only|-v)
				get_values=1 ;;
			USE|STAGE3_USE)
				if [ -n "${get_type:-}" ]; then
					error "Multiple 'stage3' variable types specified in" \
						"arguments '${*}'"
					return 1
				else
					get_type='USE'
				fi
				;;
			PYTHON_SINGLE_TARGET|STAGE3_PYTHON_SINGLE_TARGET)
				if [ -n "${get_type:-}" ]; then
					error "Multiple 'stage3' variable types specified in" \
						"arguments '${*}'"
					return 1
				else
					get_type='PYTHON_SINGLE_TARGET'
				fi
				;;
			PYTHON_TARGETS|STAGE3_PYTHON_TARGETS)
				if [ -n "${get_type:-}" ]; then
					error "Multiple 'stage3' variable types specified in" \
						"arguments '${*}'"
					return 1
				else
					get_type='PYTHON_TARGETS'
				fi
				;;
			*)
				warn "Invalid 'stage3' variable '${get_type}' from arguments" \
					"'${*:-}'"
				return 1
				;;
		esac
	done

	unset get_arg

	if [ $(( get_cache )) -eq 0 ] && [ -z "${get_type:-}" ]; then
		return 1
	fi

	get_result=''

	if [ -z "${stage3_flags:+"set"}" ]; then
		stage3_flags="$( cat "${stage3_flags_file}" )"
		export stage3_flags

		print "get_stage3: Caching stage3 data ..."
	else
		print "get_stage3: Using get_cached stage3 data ..."
	fi

	if [ $(( get_cache )) -ne 0 ]; then
		return 0
	fi
	unset get_cache

	get_result="$( # <- Syntax
			echo "${stage3_flags}" |
				grep -- "^STAGE3_${get_type}=" |
				cut -d'"' -f 2
		)" # ' # <- Syntax
	print "get_stage3: get_result for '${get_type}' is '${get_result}'"

	if [ "${get_type}" = 'USE' ]; then
		# Remove USE flags which we know we don't want, or which apply to
		# multiple packages, but can (problematically) only be present for one
		# package per installation ROOT...

		get_exclude=''
		case "$( # <- Syntax
				echo "${ARCH:-"${arch:-}"}" |
					tr '[:upper:]' '[:lower:]'
			)" in
				'amd64')
					# 'cet' is a post-2020 feature on Intel and Zen 3+ AMD
					# CPUs.
					#
					# However, the same flag enables the
					# '--enable-standard-branch-protection' flag when building
					# sys-devel/gcc on arm64 platforms, so we don't want to
					# unilaterally exclude it (on arm, at least) – and even
					# disabling the feature on amd64 is a minor optimisation
					# for older (pre-2020) processors.
					#
					if ! grep -Fiqw 'cet' /proc/cpuinfo; then
						get_exclude='cet|'
					fi
					;;
		esac
		# net-mail/dovecot now depends on dev-libs/libpcre2[pcre32]...
		get_exclude="${get_exclude:-}cpudetection|doc|egrep-fgrep|ensurepip|hostname|installkernel|kill|pcre16|pcre32|pop3|qmanifest|qtegrity|smartcard|su|test-rust|tmpfiles|tofu"
		get_result="$( # <- Syntax
				echo "${get_result}" |
					xargs -rn 1 |
					grep -Ev "^(${get_exclude})$" |
					xargs -r
			)"
		unset get_exclude
		print "get_stage3: get_result for USE('${get_type}') after filter is" \
			"'${get_result}'"

		entries='' entry=''
		entries="$( # <- Syntax
				echo "${stage3_flags}" |
					grep -- '^STAGE3_PYTHON_SINGLE_TARGET=' |
					cut -d'"' -f 2
			)" # ' # <- Syntax
		print "get_stage3: entries for SINGLE_TARGET is '${entries}'"

		for entry in ${entries}; do
			get_result="${get_result:+"${get_result} "}python_single_target_${entry}"
		done
		print "get_stage3: get_result for USE('${get_type}') after single is" \
			"'${get_result}'"

		entries="$( # <- Syntax
				echo "${stage3_flags}" |
					grep -- '^STAGE3_PYTHON_TARGETS=' |
					cut -d'"' -f 2
			)" # ' # <- Syntax
		print "get_stage3: entries for TARGETS is '${entries}'"

		for entry in ${entries}; do
			get_result="${get_result:+"${get_result} "}python_targets_${entry}"
		done
		print "get_stage3: get_result for USE('${get_type}') after targets is" \
			"'${get_result}'"

		unset entry entries
	fi

	if [ -z "${get_result:-}" ]; then
		unset get_result get_values get_type
		return 1
	fi
	if [ $(( get_values )) -eq 0 ]; then
		printf '%s="%s"\n' "${get_type}" "${get_result}"
	else
		echo "${get_result}"
	fi

	unset get_result get_values get_type

	return 0
}  # get_stage3

setenv() {
	# Portage resolves effective values from the current environment.  Once an
	# exported Portage input changes, either cached root/target snapshot may be
	# stale, so mark both dirty; the next cached lookup refreshes its scope with
	# one batched portageq envvar call.  --env-only reads the live shell for that
	# call and bypasses the snapshots.

	if [ -z "${1:-}" ]; then
		return 1
	fi

	se_var="${1}"
	se_val=''
	se_out=''
	se_name=''

	se_name="${se_var%%"="*}"
	if ! echo "${se_name}" | grep -q -- '^[a-zA-Z_][a-zA-Z_0-9]*$'; then
		die "setenv: '${se_name}' is not a valid variable name"
	else
		if [ "${se_name}" != "${se_var}" ]; then
			# 'setenv VAR=VAL'-style...
			se_val="${se_var#*"="}"
			se_var="${se_name}"
			if [ -n "${2:-}" ]; then
				print "setenv: '${*}' contains unexpected follow-on" \
					"arguments, appending to initial values '${se_val:-}'"
				shift
				set -- "${se_val:-}" "${@:-}"
			else
				set -- "${se_val:-}"
			fi
			se_val=''
		else
			# 'setenv VAR VAL'-style...
			if [ -n "${2:-}" ]; then
				shift
			else
				set --
			fi
		fi
	fi

	eval "se_val=\${${se_var}:-}"

	if [ -n "${se_val:+"set"}" ] && [ -n "${*:+"set"}" ] &&
			[ "${se_val}" = "${*}" ]
	then
		print "setenv: ${se_var} value '${se_val}' is unchanged"
	else
		export "${se_var}=${*:-}"
		invalidate_portage_env_cache

		se_out="$( # <- Syntax
				eval "echo \"\${${se_var}:-}\"" |
					xargs -r
			)"
		print "setenv: ${se_var} updated to '${se_out:-}'"
	fi

	if [ "${se_var}" = 'PKGDIR' ]; then
		validate_pkgdir_metadata ||
			die "Failed to validate metadata for PKGDIR '${PKGDIR}'"
		configure_pkgdir_seed
	fi

	unset se_name se_out se_val se_var
}  # setenv

usex() {
	usex_var="${1:-}"
	usex_true="${2:-}"
	usex_false="${3:-}"
	usex_value=''

	if [ -z "${usex_var:-}" ]; then
		printf '%s' "${usex_false:-}"
	else
		usex_value="$( eval echo "\${${usex_var}}" )"
		if [ -n "${usex_value:-}" ]; then
			printf '%s' "${usex_true:-}"
		else
			printf '%s' "${usex_false:-}"
		fi
	fi

	unset usex_value usex_false usex_true usex_var
}  # usex

invalidate_portage_env_cache() {
	portage_env_cache_root_dirty=1
	portage_env_cache_target_dirty=1
}  # invalidate_portage_env_cache

portage_envvar_key_allowed() {
	pek_key="${1:-}"
	case " ${portage_envvar_keys} " in
		*" ${pek_key} "*)	unset pek_key; return 0 ;;
	esac
	if echo "${pek_key}" | grep -Eq -- '^LIBDIR_[A-Za-z0-9_]+$'; then
		unset pek_key
		return 0
	fi
	unset pek_key
	return 1
}  # portage_envvar_key_allowed

# N.B. Round-bracket to run in sub-shell...
validate_portage_env_snapshot() (
	ves_snapshot="${1:-}"
	ves_names=''

	[ -n "${ves_snapshot:-}" ] || return 1

	while IFS= read -r ves_line || [ -n "${ves_line:-}" ]; do
		[ -n "${ves_line:-}" ] || return 1
		ves_name="${ves_line%%=*}"
		[ "${ves_name}" != "${ves_line}" ] || return 1
		echo "${ves_name}" |
			grep -Eq -- '^[A-Za-z_][A-Za-z0-9_]*$' || return 1
		portage_envvar_key_allowed "${ves_name}" || return 1
		case " ${ves_names} " in
			*" ${ves_name} "*)
				return 1 ;;
		esac
		ves_names="${ves_names:+"${ves_names} "}${ves_name}"
	done <<-EOF
		${ves_snapshot}
	EOF

	for ves_name in ${portage_envvar_keys}; do
		case " ${ves_names} " in
			*" ${ves_name} "*)
				: ;;
			*)
				return 1 ;;
		esac
	done
	for ves_name in ${ves_names}; do
		eval "unset ${ves_name}"
	done
	eval "${ves_snapshot}" || return 1

	for ves_name in ${ves_names}; do
		eval "ves_set=\${${ves_name}+x}"
		[ "${ves_set:-}" = x ] || return 1
		if eval "printf '%s' \"\${${ves_name}}\"" |
				LC_ALL='C' grep -q '[[:cntrl:]]'
		then
			return 1
		fi
	done
)  # validate_portage_env_snapshot

refresh_portage_env_cache() {
	rpec_scope="${1:-}"
	rpec_snapshot=''
	rpec_rc=0

	if rpec_snapshot="$( # <- Syntax
			# shellcheck disable=SC2086 # Intentional allowlist expansion.
			LC_ALL='C' portageq envvar -v \
				${portage_envvar_keys} 'LIBDIR_*'
		)"
	then
		rpec_rc=0
	else
		rpec_rc=${?}
	fi
	# portageq reports status 1 when an explicitly requested variable is unset,
	# but still emits a complete KEY='' assignment snapshot.
	if { [ $(( rpec_rc )) -ne 0 ] && [ $(( rpec_rc )) -ne 1 ]; } ||
			! validate_portage_env_snapshot "${rpec_snapshot}"
	then
		warn "Unable to obtain a valid batched Portage environment snapshot" \
			"for ROOT='${ROOT:-/}', SYSROOT='${SYSROOT:-/}'," \
			"PORTAGE_CONFIGROOT='${PORTAGE_CONFIGROOT:-/}' (portageq status" \
			"${rpec_rc})"
		unset rpec_rc rpec_snapshot rpec_scope
		return 1
	fi

	case "${rpec_scope}" in
		root)
			portage_env_cache_root="${rpec_snapshot}"
			portage_env_cache_root_ROOT="${ROOT-}"
			portage_env_cache_root_SYSROOT="${SYSROOT-}"
			portage_env_cache_root_PORTAGE_CONFIGROOT="${PORTAGE_CONFIGROOT-}"
			portage_env_cache_root_dirty=0
			;;
		target)
			portage_env_cache_target="${rpec_snapshot}"
			portage_env_cache_target_ROOT="${ROOT-}"
			portage_env_cache_target_SYSROOT="${SYSROOT-}"
			portage_env_cache_target_PORTAGE_CONFIGROOT="${PORTAGE_CONFIGROOT-}"
			portage_env_cache_target_dirty=0
			;;
		*)
			unset rpec_rc rpec_snapshot rpec_scope
			return 1
			;;
	esac
	print "Cached batched Portage environment for ${rpec_scope} scope" \
		"(ROOT='${ROOT:-/}', SYSROOT='${SYSROOT:-/}'," \
		"PORTAGE_CONFIGROOT='${PORTAGE_CONFIGROOT:-/}')"
	unset rpec_rc rpec_snapshot rpec_scope
}  # refresh_portage_env_cache

ensure_portage_env_cache() {
	epec_scope='target'
	if [ "${ROOT:-/}" = '/' ] && [ "${SYSROOT:-/}" = '/' ] &&
			[ "${PORTAGE_CONFIGROOT:-/}" = '/' ]
	then
		epec_scope='root'
	fi

	case "${epec_scope}" in
		root)
			if [ $(( portage_env_cache_root_dirty )) -eq 1 ] ||
					[ -z "${portage_env_cache_root:-}" ] ||
					[ "${portage_env_cache_root_ROOT}" != "${ROOT-}" ] ||
					[ "${portage_env_cache_root_SYSROOT}" != "${SYSROOT-}" ] ||
					[ "${portage_env_cache_root_PORTAGE_CONFIGROOT}" != "${PORTAGE_CONFIGROOT-}" ]
			then
				refresh_portage_env_cache root || {
					unset epec_scope
					return 1
				}
			fi
			;;
		target)
			if [ $(( portage_env_cache_target_dirty )) -eq 1 ] ||
					[ -z "${portage_env_cache_target:-}" ] ||
					[ "${portage_env_cache_target_ROOT}" != "${ROOT-}" ] ||
					[ "${portage_env_cache_target_SYSROOT}" != "${SYSROOT-}" ] ||
					[ "${portage_env_cache_target_PORTAGE_CONFIGROOT}" != "${PORTAGE_CONFIGROOT-}" ]
			then
				refresh_portage_env_cache target || {
					unset epec_scope
					return 1
				}
			fi
			;;
	esac
	unset epec_scope
}  # ensure_portage_env_cache

# N.B. Round-bracket to run in sub-shell...
get_portage_envvar() (
	gpe_key="${1:-}"

	[ -n "${gpe_key:-}" ] && [ -z "${2:-}" ] || return 1

	portage_envvar_key_allowed "${gpe_key}" || {
		warn "Refusing unrecognised Portage environment key '${gpe_key}'"
		return 1
	}
	ensure_portage_env_cache || return 1

	if [ "${ROOT:-/}" = '/' ] && [ "${SYSROOT:-/}" = '/' ] &&
			[ "${PORTAGE_CONFIGROOT:-/}" = '/' ]
	then
		gpe_snapshot="${portage_env_cache_root}"
	else
		gpe_snapshot="${portage_env_cache_target}"
	fi
	eval "${gpe_snapshot}" || return 1

	eval "gpe_set=\${${gpe_key}+x}"
	[ "${gpe_set:-}" = x ] || return 1

	eval "printf '%s\n' \"\${${gpe_key}}\""
)  # get_portage_envvar

report_portage_envvar() {
	rpe_key="${1:-}"
	rpe_value="$( get_portage_envvar "${rpe_key}" )" || {
		unset rpe_key rpe_value
		return 1
	}
	output '%-20s= "%s"\n' "${rpe_key}" "${rpe_value}"
	unset rpe_key rpe_value
}  # report_portage_envvar

report_portage_environment() {
	ensure_portage_env_cache || return 1
	for rpe_key in CFLAGS LDFLAGS ROOT SYSROOT PORTAGE_CONFIGROOT FEATURES \
		ACCEPT_LICENSE ACCEPT_KEYWORDS USE PYTHON_SINGLE_TARGET PYTHON_TARGETS \
		MAKEOPTS EMERGE_DEFAULT_OPTS DISTDIR PKGDIR PORTAGE_LOGDIR
	do
		report_portage_envvar "${rpe_key}" || {
			unset rpe_key
			return 1
		}
	done
	unset rpe_key
}  # report_portage_environment

get_package_flags() {
	gpfs_pkg="${1:-}"
	[ -n "${gpfs_pkg:-}" ] || return 1

	emerge --ignore-default-opts --color=n --nodeps --pretend --verbose \
				"${gpfs_pkg}" 2>&1 |
			grep -F 'USE=' |
			awk -F'"' '{print $2}' |
			tr -d '()' |
			sed -r 's/[%\*]+( |$)/\1/g'

	unset gpfs_pkg
}  # get_package_flags

get_package_flag() {
	gpf_pkg="${1:-}"
	gpf_rc=0

	if [ -z "${2:-}" ]; then
		return 1
	fi
	shift
	if [ "${1}" = '--' ]; then
		if [ -z "${2:-}" ]; then
			return 1
		fi
		shift
	fi

	gpf_flags="$( echo "${*}" | sed 's/\s/|/g' )"
	echo " $( get_package_flags "${gpf_pkg}" ) " |
		sed 's/ /  /g' |
		grep -Eq " (${gpf_flags}) "
	gpf_rc=${?}

	unset gpf_pkg

	if [ $(( gpf_rc )) -eq 0 ]; then
		unset gpf_rc
		return 0
	else
		unset gpf_rc
		return 1
	fi
}  # get_package_flag

filter_portage_flags() {
	#
	# filter_portage_flags [--env-only] <flag> [flag...] -- <value> [value...]
	#
	# With '--env-only' the source of current values is the environment,
	# without '--env-only' the cached Portage snapshot supplies the canonical
	# values of the specified flags
	#
	# e.g.
	#
	#  $ USE='a b c'
	#  $  filter_portage_flags USE -- 'b'
	#  setenv USE="a c"; export USE;
	#  $ echo "${USE}"
	#  a b c
	#  $ eval "$( filter_portage_flags USE -- 'b' )"
	#  $ echo "${USE}"
	#  a c
	#

	ftcf_env_only=0
	ftcf_flags=''
	ftcf_vars=''
	ftcf_var=''
	ftcf_val=''
	ftcf_corrected=0
	ftcf_match=''
	ftcf_rc=1

	if [ -n "${1:-}" ] && [ "${1}" = '--env-only' ]; then
		ftcf_env_only=1
		if [ -n "${2:-}" ]; then
			shift
		else
			set --
		fi
	fi

	while [ -n "${1:-}" ] && [ "${1}" != '--' ]; do
		ftcf_vars="${ftcf_vars:+"${ftcf_vars} "}${1}"
		if [ -n "${2:-}" ]; then
			shift
		else
			set --
		fi
	done
	[ "${1}" = '--' ] && shift

	[ -n "${ftcf_vars:-}" ] || return 0
	[ -n "${*:-}" ] || return 0
	if [ $(( ftcf_env_only )) -eq 0 ]; then
		ensure_portage_env_cache ||
			die 'Unable to resolve Portage environment for flag filtering'
	fi

	for ftcf_var in ${ftcf_vars}; do
		if [ $(( ftcf_env_only )) -eq 0 ]; then
			ftcf_val="$( get_portage_envvar "${ftcf_var}" )" ||
				die "Unable to resolve Portage variable '${ftcf_var}'"
		else
			ftcf_val="$( eval "echo \"\${${ftcf_var}}\"" )"
		fi
		print "filter_portage_flags: portage variable '${ftcf_var:-}' has" \
			"value '${ftcf_val:-}'"
		if echo "${ftcf_val}" | grep -Fq -- "'"; then
			warn "filter_portage_flags(): Value incorrectly quoted for" \
				"variable '${ftcf_var}'"
			ftcf_val="$( echo "${ftcf_val}" | sed "s/^'\+// ; s/'\+$//" )"
			ftcf_corrected=1
		fi

		ftcf_flags="$( # <- Syntax
				echo "${@:-}" |
					xargs -rn 1 |
					sort |
					uniq |
					xargs -r |
					sed 's/\s\+/|/g'
			)"
		if echo " ${ftcf_val} " | grep -Eq -- " (${ftcf_flags}) "; then
			print "filter_portage_flags: Value '${ftcf_val}' for variable" \
				"'${ftcf_var}' contains to-be-filtered flags '${ftcf_flags}'"
			ftcf_rc=0
			case "${ftcf_var}" in
				*FLAGS)
					# Accept CFLAGS, etc. without prefix...
					ftcf_match='(-[fm])?' ;;
				*)
					ftcf_match='(-)?' ;;
			esac
			ftcf_val="$( # <- Syntax
					echo "${ftcf_val}" |
						xargs -rn 1 |
						grep -Ev -- "^${ftcf_match:-}(${ftcf_flags})$" |
						xargs -r
				)"
			if echo " ${ftcf_val} " | grep -Eq -- " (${ftcf_flags}) "; then
				warn "filter_portage_flags(): After filtering, variable" \
					"'${ftcf_var}' still contains flags to be removed"
			fi
			print "filter_portage_flags: Updated variable '${ftcf_var}' has" \
				"value '${ftcf_val}' after removing flags '${ftcf_flags}'"
			echo "setenv ${ftcf_var}=\"${ftcf_val}\" ; export ${ftcf_var} ;"
		elif [ $(( ftcf_corrected )) -eq 1 ]; then
			print "filter_portage_flags: Updated variable '${ftcf_var}' has" \
				"value '${ftcf_val}' after correcting quoting"
			echo "setenv ${ftcf_var}=\"${ftcf_val}\" ; export ${ftcf_var} ;"
		fi

		ftcf_corrected=0
		ftcf_match=''
	done

	unset ftcf_match ftcf_corrected ftcf_val ftcf_var ftcf_vars ftcf_flags \
		ftcf_env_only

	if [ $(( ftcf_rc )) -eq 0 ]; then
		unset ftcf_rc
		return 0
	else
		unset ftcf_rc
		return 1
	fi
}  # filter_portage_flags

filter_toolchain_flags() {
	# N.B. filter_toolchain_flags only outputs the commands to be eval()'d, it
	#      doesn't apply changes!

	if [ -n "${1:-}" ] && [ -n "${2:-}" ] && [ "${1}" = '--env-only' ]; then
		shift
		filter_portage_flags --env-only \
			CFLAGS CGO_CFLAGS \
			CXXFLAGS CGO_CXXFLAGS \
			FFLAGS FCFLAGS CGO_FFLAGS \
			LDFLAGS CGO_LDFLAGS FLFLAGS -- "${@:-}"
	else
		filter_portage_flags \
			CFLAGS CGO_CFLAGS \
			CXXFLAGS CGO_CXXFLAGS \
			FFLAGS FCFLAGS CGO_FFLAGS \
			LDFLAGS CGO_LDFLAGS FLFLAGS -- "${@:-}"
	fi
}  # filter_toolchain_flags

# N.B. Round-bracket to run in sub-shell...
filter_use_flags() (
	if [ -n "${1:-}" ] && [ -n "${2:-}" ] && [ "${1}" = '--env-only' ]; then
		shift
		eval "$( filter_portage_flags --env-only USE -- "${@:-}" )"
	else
		eval "$( filter_portage_flags USE -- "${@:-}" )"
	fi

	echo "${USE:-}"
)  # filter_use_flags

# N.B. Round-bracket to run in sub-shell...
filter_features_flags() (
	if [ -n "${1:-}" ] && [ -n "${2:-}" ] && [ "${1}" = '--env-only' ]; then
		shift
		eval "$( filter_portage_flags --env-only FEATURES -- "${@:-}" )"
	else
		eval "$( filter_portage_flags FEATURES -- "${@:-}" )"
	fi

	echo "${FEATURES:-}"
)  # filter_features_flags

map_p_to_pn() {
	arg=''

	if [ -z "${*:-}" ] || [ "${*:-}" = '-' ]; then
		# shellcheck disable=SC2046
		set -- $( cat - )
	fi

	[ -n "${*:-}" ] || return 1

	if command -v qatom >/dev/null 2>&1; then
		for arg in "${@}"; do
			qatom -CF '%{CATEGORY}/%{PN}' "${arg}"
		done
	else
		for arg in "${@}"; do
			echo "${arg}" |
				sed -r 's|^(.*)-[0-9].*$|\1|'
		done
	fi

	unset arg
}  # map_p_to_pn

resolve_python_flags() {
	# Ensure that USE, PYTHON_SINGLE_TARGET, and PYTHON_TARGETS are all in sync
	# with each other...
	#
	resolve_use="${1:-}"
	resolve_python_single_target="${2:-}"
	resolve_python_targets="${3:-}"

	#inherit USE PYTHON_SINGLE_TARGET PYTHON_TARGETS python_targets

	resolve_target=''

	# We seem to have a weird situation where USE and PYTHON_*
	# variables are not in sync with each other...?
	ensure_portage_env_cache || die "Unable to resolve the Portage Python environment"
	resolve_portage_use="$( get_portage_envvar 'USE' )" ||
		die "Unable to resolve Portage USE"
	resolve_portage_single="$( get_portage_envvar 'PYTHON_SINGLE_TARGET' )" ||
		die "Unable to resolve Portage PYTHON_SINGLE_TARGET"
	resolve_portage_targets="$( get_portage_envvar 'PYTHON_TARGETS' )" ||
		die "Unable to resolve Portage PYTHON_TARGETS"
	resolve_use="${USE:+"${USE} "}${resolve_use:+"${resolve_use} "}${resolve_portage_use}"
	resolve_python_single_target="${PYTHON_SINGLE_TARGET:-} ${resolve_python_single_target:-} ${resolve_portage_single}${python_targets:+" ${python_targets%%" "*}"}"
	resolve_python_targets="${PYTHON_TARGETS:-} ${resolve_python_targets:-} ${resolve_portage_targets} ${python_targets:-}"

	for resolve_target in ${resolve_python_single_target:-}; do
		resolve_target="python_single_target_${resolve_target}"
		if ! echo "${resolve_use:-}" | grep -q -- "${resolve_target}"; then
			resolve_use="${resolve_use:+"${resolve_use} "}${resolve_target}"
		fi
	done
	for resolve_target in ${resolve_python_targets:-}; do
		resolve_target="python_targets_${resolve_target}"
		if ! echo "${resolve_use:-}" | grep -q -- "${resolve_target}"; then
			resolve_use="${resolve_use:+"${resolve_use} "}${resolve_target}"
		fi
	done

	for resolve_target in ${resolve_use:-}; do
		case "${resolve_target}" in
			python_single_target_*)
				resolve_target="$( # <- Syntax
						echo "${resolve_target}" |
							sed 's/^python_single_target_//'
					)"
				if ! echo " ${resolve_python_single_target:-} " |
						grep -q -- " ${resolve_target} "
				then
					resolve_python_single_target="${resolve_python_single_target:+"${resolve_python_single_target} "}${resolve_target}"
				fi
				;;
			python_targets_*)
				resolve_target="$( # <- Syntax
						echo "${resolve_target}" |
							sed 's/^python_targets_//'
					)"
				if ! echo " ${resolve_python_targets} " |
						grep -q -- " ${resolve_target} "
				then
					resolve_python_targets="${resolve_python_targets:+"${resolve_python_targets} "}${resolve_target}"
				fi
				;;
		esac
	done
	printf 'setenv %s="%s"\n' 'USE' "$( # <- Syntax
			echo "${resolve_use}" |
				xargs -rn 1 |
				sort |
				uniq |
				xargs -r
		)"
	# Auto-select greatest value... is this reasonable?
	printf 'setenv %s="%s"\n' 'PYTHON_SINGLE_TARGET' "$( # <- Syntax
			echo "${resolve_python_single_target}" |
				xargs -rn 1 |
				sort -V |
				uniq |
				tail -n 1
		)"
	printf 'setenv %s="%s"\n' 'PYTHON_TARGETS' "$( # <- Syntax
			echo "${resolve_python_targets}" |
				xargs -rn 1 |
				sort |
				uniq |
				xargs -r
		)"

	unset resolve_portage_targets resolve_portage_single resolve_portage_use \
		resolve_target resolve_python_targets resolve_python_single_target resolve_use

	return 0
}  # resolve_python_flags

partition_python_rebuild_packages() {
	# Split a package list according to whether the currently visible ebuild can
	# use at least one of the requested Python implementations.  Packages such
	# as backports for functionality added to a newer interpreter legitimately
	# disappear from the dependency graph during an implementation transition;
	# asking Portage to rebuild them with an unsupported target makes the whole
	# cleanup fail on REQUIRED_USE before it can remove the obsolete package.
	python_rebuild_targets="${1:-}"
	shift
	python_rebuild_packages=''
	python_obsolete_packages=''

	for python_rebuild_atom in "${@}"; do
		python_rebuild_cpv="$(
				portageq best_visible "${ROOT:-/}" \
					"${python_rebuild_atom}"
			)" || {
			python_obsolete_packages="${python_obsolete_packages:+"${python_obsolete_packages} "}${python_rebuild_atom}"
			continue
		}
		python_rebuild_iuse="$(
				portageq metadata "${ROOT:-/}" ebuild \
					"${python_rebuild_cpv}" IUSE
			)" || return 1
		python_rebuild_has_target=0
		python_rebuild_is_compatible=0

		for python_rebuild_flag in ${python_rebuild_iuse}; do
			python_rebuild_flag="${python_rebuild_flag#[+-]}"
			case "${python_rebuild_flag}" in
				python_single_target_*)
					python_rebuild_has_target=1
					python_rebuild_target="${python_rebuild_flag#python_single_target_}"
					;;
				python_targets_*)
					python_rebuild_has_target=1
					python_rebuild_target="${python_rebuild_flag#python_targets_}"
					;;
				*)
					continue
					;;
			esac

			for python_rebuild_requested in ${python_rebuild_targets}; do
				if [ "${python_rebuild_target}" = \
						"${python_rebuild_requested}" ]
				then
					python_rebuild_is_compatible=1
					break
				fi
			done
		done

		if [ $(( python_rebuild_has_target )) -ne 0 ] &&
				[ $(( python_rebuild_is_compatible )) -eq 0 ]
		then
			python_obsolete_packages="${python_obsolete_packages:+"${python_obsolete_packages} "}${python_rebuild_atom}"
		else
			python_rebuild_packages="${python_rebuild_packages:+"${python_rebuild_packages} "}${python_rebuild_atom}"
		fi
	done
	python_rebuild_packages="$(
			echo "${python_rebuild_packages}" |
				xargs -rn 1 |
				sort -u |
				xargs -r
		)"
	python_obsolete_packages="$(
			echo "${python_obsolete_packages}" |
				xargs -rn 1 |
				sort -u |
				xargs -r
		)"

	unset python_rebuild_atom python_rebuild_cpv python_rebuild_flag \
		python_rebuild_has_target python_rebuild_is_compatible \
		python_rebuild_iuse python_rebuild_requested python_rebuild_target \
		python_rebuild_targets
	return 0
}  # partition_python_rebuild_packages

save_failed() {
	#inherit PORTAGE_LOGDIR PORTAGE_LOGDIR
	sf_rc=0

	# Save failed build logs...
	# (e.g. /var/tmp/portage/app-misc/mime-types-9/temp/build.log)
	# (e.g. /var/tmp/portage/net-misc/dhcpcd-10.0.6-r2/work/dhcpcd-10.0.6/config.log)

	#[ -n "${trace:-}" ] || set -o xtrace

	sf_d=''
	ensure_portage_env_cache || return 1
	sf_d="${PORTAGE_TMPDIR:-"$(get_portage_envvar 'PORTAGE_TMPDIR')"}"
	sf_d="${sf_d%/}/portage"

	# We can't rely on findutils being present...
	#
	# shellcheck disable=SC2012
	if [ -n "$( # <- Syntax
				if command -v find >/dev/null 2>&1; then
					# shellcheck disable=SC2227
					find "${sf_d}" 2>/dev/null \
							-mindepth 4 \
							-maxdepth 5 \
							-name 'build.log' -or -name 'config.log' \
							-type f \
							-print |
						head -n 1 || :
				else
					ls -1 2>/dev/null \
							"${sf_d}"/*/*/temp/build.log \
							"${sf_d}"/*/*/work/*/config.log |
						head -n 1 || :
				fi
			)" ]
	then
		sf_l='' sf_f=''

		sf_l="${PORTAGE_LOGDIR:-"$(get_portage_envvar 'PORTAGE_LOGDIR')"}"
		mkdir -p "${sf_l%/}"/failed

		for sf_f in $(
				if command -v find >/dev/null 2>&1; then
					# Assume that only at most one of each of these two files
					# may exist across these two levels...
					#
					# shellcheck disable=SC2227
					find "${sf_d}" 2>/dev/null \
							-mindepth 4 \
							-maxdepth 5 \
							-name 'build.log' -or -name 'config.log' \
							-type f \
							-print
				else
					ls -1 2>/dev/null \
							"${sf_d}"/*/*/temp/build.log \
							"${sf_d}"/*/*/work/*/config.log
				fi
			)
		do
			[ -e "${sf_f}" ] || continue

			sf_type='' sf_pkg='' sf_cat=''
			sf_rc=1
			sf_type="$( echo "${sf_f}" | rev | cut -d'/' -f 1 | rev )"
			case "${sf_type}" in
				build.log)
					sf_cat="$( echo "${sf_f}" | rev | cut -d'/' -f 4 | rev )"
					sf_pkg="$( echo "${sf_f}" | rev | cut -d'/' -f 3 | rev )"
					;;
				config.log)
					sf_cat="$( echo "${sf_f}" | rev | cut -d'/' -f 5 | rev )"
					sf_pkg="$( echo "${sf_f}" | rev | cut -d'/' -f 4 | rev )"
					;;
				*)
					warn "Unknown log type '${sf_type}'"
					continue
					;;
			esac
			mkdir --parents "${sf_l%/}/failed/${sf_cat}"
			mv 2>/dev/null --verbose "${sf_f}" \
				"${sf_l%/}/failed/${sf_cat}/${sf_pkg}-${sf_type}" || :
			rmdir \
					--ignore-fail-on-non-empty \
					--parents \
				"$( dirname "${sf_f}" )" "${sf_l%/}/failed/${sf_cat}" || :
			unset sf_type sf_pkg sf_cat
		done
		unset sf_f sf_l
	fi

	unset sf_d

	#[ -n "${trace:-}" ] || set +o xtrace

	return ${sf_rc}
}  # save_failed

do_emerge() {
	#inherit USE ROOT
	do_emerge_arg=''
	do_emerge_args=''
	#do_emerge_opts=''
	#do_emerge_features=''
	do_emerge_rc=0

	for do_emerge_arg in "${@:-}"; do
		[ -n "${do_emerge_arg:-}" ] &&
			do_emerge_args="${do_emerge_args:+"${do_emerge_args} "}'${do_emerge_arg}'"
	done

	[ -n "${do_emerge_args:-}" ] || return 1

	if [ $(( $(
				localedef --list-archive 2>/dev/null |
					grep -cF -e 'utf8' -e 'UTF-8'
			) )) -eq 0 ]
	then
		mkdir -p /usr/lib/locale
		mkdir -p /var/cache/locale
		localedef --replace -f UTF-8 -i C C.UTF-8 --force 2>/dev/null
	fi

	# '--root-deps' also appears to be broken similarly to '--deep' and
	# '--usepkgonly', but is supposed only to affect packages with EAPI 6 and
	# earlier.  In actuality, it seems to prevent root dependencies from being
	# considered at all for EAPI 7 and 8 packages - which is broadly the
	# opposite of its stated function :o
	#
	#if [ -n "${ROOT:-}" ] && [ "${ROOT}" != '/' ]; then
	#	do_emerge_opts='--root-deps'
	#fi

	for do_emerge_arg in "${@}"; do
		shift
		case "${do_emerge_arg:-}" in
			'')
				:
				;;

			'--unmerge-defaults')
				set -- "${@}" \
					--implicit-system-deps=n \
					--verbose=n \
					--with-bdeps=n \
					--with-bdeps-auto=n \
					--unmerge
				;;

			'--depclean-defaults')
				# With '--verbose=n', if there's nothing to remove then we're
				# prompted to run again in reverse mode to see further
				# dependencies - but with '--verbose=y', if there *is* anything
				# to remove then every removed filesystem object is listed
				# individually... really, these options should be controlled by
				# two separate parameters :(
				set -- "${@}" \
					--implicit-system-deps=n \
					--verbose=n \
					--with-bdeps=n \
					--with-bdeps-auto=n \
					--depclean
				;;

			'--defaults'|'--'*'-defaults')
				# shellcheck disable=SC2086
				set -- "${@}" \
					--backtrack=100 \
					--binpkg-respect-use=y \
					--quiet-build=y \
					  ${opts:-} \
					--verbose=y \
					--verbose-conflicts  # \
					  #${do_emerge_opts}

				case "${do_emerge_arg}" in
					'--defaults')
						:
						;;

					# --with-bdeps*=y
					'--build-defaults')
						# shellcheck disable=SC2086
						set -- "${@}" \
							  ${parallel} \
							--binpkg-changed-deps=y \
							--buildpkg=y \
							--oneshot \
							--usepkg=y \
							--with-bdeps=y \
							--with-bdeps-auto=y
							#--buildpkg=n \
							# --usepkgonly and --deep are horribly broken :(
							#--deep \
						;;

					# --buildpkg=n (but no longer)
					'--once-defaults'|'--single-defaults'|'--chost-defaults'| \
					'--initial-defaults')
						set -- "${@}" \
							--buildpkg=y \
							--usepkg=y \
							--with-bdeps=n \
							--with-bdeps-auto=n

						case "${do_emerge_arg}" in
							'--once-defaults')
								set -- "${@}" \
									--binpkg-changed-deps=y \
									--oneshot
								#do_emerge_features='-preserve-libs'
								;;
							'--single-defaults')
								set -- "${@}" \
									--binpkg-changed-deps=y
								#do_emerge_features='-preserve-libs'
								;;
							'--chost-defaults')
								# shellcheck disable=SC2086
								set -- "${@}" \
									  ${parallel} \
									--binpkg-changed-deps=y \
									--update
								;;
							'--initial-defaults')
								# shellcheck disable=SC2086
								set -- "${@}" \
									  ${parallel} \
									--binpkg-changed-deps=n \
									--update
								;;
						esac
						;;

					# --buildpkg=y
					'--multi-defaults'|'--rebuild-defaults'| \
					'--system-defaults'|'--preserved-defaults')
						# shellcheck disable=SC2086
						set -- "${@}" \
							  ${parallel} \
							--binpkg-changed-deps=y \
							--buildpkg=y \
							--with-bdeps=n \
							--with-bdeps-auto=n

						case "${do_emerge_arg}" in
							'--multi-defaults')
								set -- "${@}" \
									--usepkg=y
								;;
							'--rebuild-defaults')
								set -- "${@}" \
									--oneshot \
									--usepkg=y
								;;
							'--system-defaults')
								set -- "${@}" \
									--rebuild-if-new-slot=y \
									--rebuilt-binaries=y \
									--update \
									--usepkg=y

									# --deep is causing USE='openmp' dependency
									# resolution problems...
									#
									#--deep \
									#
									#--oneshot \
									# Did '--emptytree' and '--update' ever
									# made sense here?
									#--emptytree \
								;;
							'--preserved-defaults')
								set -- "${@}" \
									--oneshot \
									--usepkg=n
									#--buildpkg=n \
									#--emptytree \
									#--usepkg=y \
								;;
						esac
						;;

					*)
						warn "Unknown emerge defaults set '${do_emerge_arg}'"
						;;
				esac
				;;

			*)
				set -- "${@}" "${do_emerge_arg}"
				;;
		esac
	done

	# When a read-only previous generation is active, --getbinpkg asks Portage
	# to fetch a selected binary into the writable PKGDIR.  The next saved
	# generation therefore contains only packages that were reused or rebuilt,
	# rather than an ever-growing copy of every historical cache entry.
	do_emerge_usepkg='' do_emerge_getbinpkg=''
	for do_emerge_arg in "${@}"; do
		case "${do_emerge_arg}" in
			--usepkg|--usepkg=y)
				do_emerge_usepkg='y'
				;;
			--usepkg=n)
				do_emerge_usepkg='n'
				;;
			--getbinpkg|--getbinpkg=y)
				do_emerge_getbinpkg='y'
				;;
			--getbinpkg=n)
				do_emerge_getbinpkg='n'
				;;
		esac
	done
	if [ -n "${pkgdir_seed_binhost:-}" ] &&
			[ "${do_emerge_usepkg:-}" = 'y' ] &&
			[ -z "${do_emerge_getbinpkg:-}" ]
	then
		set -- "${@}" --getbinpkg=y
		info "Copying selected packages from '${pkgdir_seed_binhost}' into" \
			"the writable PKGDIR generation"
	fi
	unset do_emerge_getbinpkg do_emerge_usepkg

	if ! [ -f /srv/host/var/lib/portage/eclass/linux-info/.keep ]; then
		warn
		warn "Running emerge with ROOT='${ROOT:-"/"}' without" \
			"'eclass/linux-info' mounted into '/srv/host/var/lib/portage' -" \
			"kernel configuration dependencies will not be recorded"
		if [ -n "${DEBUG:-}" ]; then
			warn
			warn "Mounts:"
			line=''
			findmnt --real --pairs |
				sort -V |
				awk -F '"' '{print $4 " on " $2 " type " $6}' |
				while read -r line; do
					warn "  ${line}"
				done
			unset line
		fi
	fi

	print "do_emerge: Running \"emerge ${do_emerge_args}\"${USE:+" with USE='${USE}'"}" \
		"${ROOT:+" with ROOT='${ROOT}'"}"

	# Not required when all arguments are quoted...
	#
	#do_emerge_args="$( echo "${do_emerge_args}" | sed -r 's/(<|>)/\\\1/g' )"

	#FEATURES="${do_emerge_features:-}" \
	emerge --ignore-default-opts --color=y "${@:-}" || do_emerge_rc="${?}"
	output "   -> ${do_emerge_rc}"

	if [ $(( do_emerge_rc )) -eq 0 ]; then
		do_emerge_dir='var/lib/portage/eclass/linux-info'
		if [ -d "${ROOT:-}/${do_emerge_dir}/" ]; then
			if [ ! -d "/srv/host/${do_emerge_dir}" ]; then
				warn "'${ROOT:-}/${do_emerge_dir}/' exists but"
					"'/srv/host/${do_emerge_dir}' is not mounted"
			else
				do_emerge_li='' do_emerge_f='' do_emerge_s1=0 do_emerge_s2=0

				print "do_emerge: Looking for kernel configuration hints in" \
					"'${ROOT:-}/${do_emerge_dir}/' ..."

				for do_emerge_li in "${ROOT:-}/${do_emerge_dir}"/*; do
					do_emerge_f="$( basename "${do_emerge_li}" )"

					[ "${do_emerge_f}" = '.keep' ] &&
						continue

					print " .. found file '${do_emerge_f}'"

					do_emerge_s1="$( stat -c '%s' "${do_emerge_li}" )"
					if [ -s "/srv/host/${do_emerge_dir}/${do_emerge_f}" ]; then
						print " .... comparing to exisiting file" \
							"'/srv/host/${do_emerge_dir}/${do_emerge_f}'"

						do_emerge_s2="$(
								stat -c '%s' \
									"/srv/host/${do_emerge_dir}/${do_emerge_f}"
							)"
					else
						do_emerge_s2=0
					fi
					if [ $(( do_emerge_s1 )) -ne $(( do_emerge_s2 )) ]; then
						print " .... file size has changed, saving" \
							"'${do_emerge_f}'"

						cp -a "${do_emerge_li}" \
								"/srv/host/${do_emerge_dir}/${do_emerge_f}" ||
							die "Unable to copy '${do_emerge_li}' to" \
								"'/srv/host/${do_emerge_dir}/${do_emerge_f}':" \
								"${?}"
					else
						print " ...... discarding identical file"
					fi
				done
				unset do_emerge_s2 do_emerge_s1 do_emerge_f do_emerge_li
			fi  # [ -d "/srv/host/${do_emerge_dir}" ]
		fi  # [ -d "${ROOT:-}/${do_emerge_dir}/" ]

		[ -f /etc/._cfg0000_hosts ] && rm -f /etc/._cfg0000_hosts

		# For some reason, after dealing with /usr/sbin being a symlink to
		# /usr/bin, the resultant /usr/sbin/etc-update isn't found when this
		# following line is encountered, despite both elements still appearing
		# in $PATH...
		LC_ALL='C' /usr/sbin/etc-update -q --automode -5
		LC_ALL='C' eselect --colour=no news read >/dev/null 2>&1
	elif ! echo "${do_emerge_args:-}" |
			grep -qw -e '--unmerge' -e '--depclean'
	then
		warn "Build failed (${do_emerge_rc}) in gentoo-base/entrypoint.sh:"
		warn "  USE='${USE:-}'"
		warn "  ROOT='${ROOT:-}'"
		warn "  \${*}='${*:-} (do_emerge_args='${do_emerge_args}')'"
		if ensure_portage_env_cache; then
			for de_var in PKGDIR CFLAGS CXXFLAGS CGO_CFLAGS CGO_CXXFLAGS \
				LDFLAGS CGO_LDFLAGS RUSTFLAGS
			do
				de_val="$( get_portage_envvar "${de_var}" )" || de_val='<unavailable>'
				warn "  ${de_var}='${de_val}'"
			done
			unset de_val de_var
		else
			warn '  Portage environment snapshot unavailable'
		fi
		de_d=''
		de_d="${PORTAGE_TMPDIR:-"$(get_portage_envvar 'PORTAGE_TMPDIR' || :)"}"
		de_d="${de_d%/}/portage"
		if [ -d "${de_d}" ]; then
			info "Looking for 'config.log' files beneath '${de_d}' ..."
			de_f=''
			find "${de_d}" -mindepth 5 -type f -name 'config.log' -print |
					while read -r de_f
			do
				warn
				warn "$( echo "${de_f}" | sed "s|^${de_d}/||" ):"
				cat "${de_f}"
			done
			save_failed
			#ls -lR "${de_d}/portage"
			unset de_f
		fi
		unset de_d
	fi  # [ $(( do_emerge_rc )) -eq 0 ]

	#unset do_emerge_opts do_emerge_args do_emerge_arg
	unset do_emerge_args do_emerge_arg

	return ${do_emerge_rc}
}  # do_emerge

select_latest_binutils() {
	# Installing a newer binutils slot does not necessarily select it, and a
	# subsequent non-oneshot @system rebuild can restore the stage3's original
	# slotted world atom.  Keep both the active tools and the selected package
	# set coherent in whichever ROOT is currently being operated on.
	binutils-config latest || return 1

	select_latest_binutils_root="${ROOT:-"/"}"
	select_latest_binutils_world="${select_latest_binutils_root%"/"}/var/lib/portage/world"
	select_latest_binutils_atoms=''
	if [ -s "${select_latest_binutils_world}" ]; then
		select_latest_binutils_atoms="$(
				sed -n '/^sys-devel\/binutils:/p' \
					"${select_latest_binutils_world}" |
					xargs -r
			)"
	fi
	for select_latest_binutils_atom in ${select_latest_binutils_atoms}; do
		emerge --deselect "${select_latest_binutils_atom}" || {
			unset select_latest_binutils_atom select_latest_binutils_atoms \
				select_latest_binutils_root select_latest_binutils_world
			return 1
		}
	done
	unset select_latest_binutils_atom select_latest_binutils_atoms \
		select_latest_binutils_root select_latest_binutils_world
	return 0
}  # select_latest_binutils

# (Heavily) modified from sys-apps/portage phase-helpers.sh:
get_libdir() {
	if [ -z "${libdir:-}" ]; then
		ensure_portage_env_cache || return 1
		libdir_ABI="$( get_portage_envvar 'ABI' )" || return 1
		if [ -z "${libdir_ABI:-}" ]; then
			libdir_ABI="$( get_portage_envvar 'DEFAULT_ABI' )" || return 1
		fi

		if [ -n "${libdir_ABI:-}" ]; then
			libdir="$( get_portage_envvar "LIBDIR_${libdir_ABI}" )" || libdir=''
		fi
		if [ -z "${libdir:-}" ]; then
			libdir="$( ld.so --help |
					grep -o '/lib[^ ]* ' |
					sort |
					uniq |
					sed 's|^/|| ; s| $||'
				)"
		fi
		if [ -z "${libdir:-}" ]; then
			libdir="lib64"
		fi

		unset libdir_ABI
	fi

	echo "${libdir}"
}  # get_libdir

validate_python_installation() {
	vpi_stage="${*:-}"

	# shellcheck disable=SC2046
	if ! test -d $(
				printf '%s/var/db/pkg/dev-lang/%s*/.' \
					"${ROOT:+"${ROOT%"/"}"}" \
					"$( # <- Syntax
						echo "${python_default_targets%%" "*}" |
							sed 's/3_/-3./'
					)"
			)
	then
		warn "No installed package found for python_default_target" \
			"'${python_default_targets%%" "*}' in ROOT '${ROOT:-"/"}'"
	else
		for python_path in "${ROOT:+"${ROOT%"/"}"}/usr/lib/$( # <- Syntax
				echo "${python_default_targets%%" "*}" |
					sed 's/_/./'
			)" \
			"${ROOT:+"${ROOT%"/"}"}/usr/lib/portage/$( # <- Syntax
				echo "${python_default_targets%%" "*}" |
					sed 's/_/./'
			)" \
			"${ROOT:+"${ROOT%"/"}"}/usr/include/$( # <- Syntax
				echo "${python_default_targets%%" "*}" |
					sed 's/_/./'
			)"
		do
			if ! test -d "${python_path}"; then
				warn "python component path '${python_path}' not found"
			else
				if [ $(( $(
						find "${python_path}" -xtype f -perm 0 -print |
							wc -l
					) )) -gt 0 ]
				then
					error "Unreadable python files found in root" \
						"'${ROOT:-"/"}':"
					find "${python_path}" -xtype f -perm 0 -exec ls -l {} + |
						sed 's/^/ERROR:   /' >&2
					warn "python installation at '${python_path}' is" \
						"broken${vpi_stage:+" at stage '${vpi_stage}'"}"
					warn "Attempting in-place fix ..."
					find "${python_path}" -type f -perm 0 -exec chmod 0644 {} +
					find "${python_path}" -type d -perm 0 -exec chmod 0755 {} +
				fi
			fi
		done
		unset python_path
	fi
}  # validate_python_installation

fix_sh_symlink() {
	symlink_root="${1:-"${ROOT:-}"}"
	symlink_msg="${2:-}"  # expected 'pre-deploy' or '@system'

	# Ensure we have a valid /bin/sh symlink in our ROOT...
	if ! [ -x "${symlink_root}"/bin/sh ]; then
		output " * Fixing ${symlink_msg:+"${symlink_msg} "}'/bin/sh' symlink ..."
		[ ! -e "${symlink_root}"/bin/sh ] || rm "${symlink_root}"/bin/sh
		ln -sf bash "${symlink_root}"/bin/sh
	fi
}  # fix_sh_symlink

if [ -n "${DEV_MODE:-}" ]; then
	cat <<EOF

*******************************************************************************
*                                                                             *
* OPERATING IN DEV_MODE                                                       *
*                                                                             *
* This script is running as it exists on-disk, overriding the container image *
* contents.  Do not use the output of this mode for reliable builds.          *
*                                                                             *
*******************************************************************************

EOF
fi
info "Starting 'gentoo-base/entrypoint.sh' ..."

[ -n "${trace:-}" ] && set -o xtrace

if set | grep -q -- '=__[A-Z]\+__$'; then
	die "Unexpanded variable(s) in environment: $( # <- Syntax
			output
			set | grep -- '=__[A-Z]\+__$' | sed 's/^/  /'
		)"
fi

ensure_portage_env_cache || die 'Unable to initialise Portage environment cache'
if [ $(( $( get_libdir | wc -l ) )) -gt 1 ]; then
	die "get_libdir() result '$(get_libdir)' is broken"
fi
print "get_libdir() returns '$(get_libdir)'"

if [ -e /etc/portage/repos.conf.host ]; then
	output
	info "Mirroring host repos.conf to container ..."
	if [ -e /etc/portage/repos.conf ]; then
		if [ -d /etc/portage/repos.conf ]; then
			for f in /etc/portage/repos.conf/*; do
				umount -q "${f}" || :
			done
		fi
		umount -q /etc/portage/repos.conf || :
		rm -rf /etc/portage/repos.conf || :

		[ -e /etc/portage/repos.conf ] &&
			mv /etc/portage/repos.conf /etc/portage/repos.conf.disabled
	fi
	cp -a /etc/portage/repos.conf.host /etc/portage/repos.conf ||
		die "Can't copy host repos.conf: ${?}"
fi

# For reasons I can't fathom, even with a verifiably correct
# /etc/portage/repos.conf structure in place, 'portageq get_repo_path / <repo>'
# is picking up '/var/db/repo/<repo>' rather than the 'location' from the file,
# and eclass overrides are also looking in the wrong place (... which feels
# like a portage bug, since the packages referring to those overrides are read
# correctly and the non-overlay eclasses in the default repo aren't being used
# either!)
#
# Update: It's because PORTDIR in /etc/portage/make.conf overrides anything in
#         /etc/portage/repos.conf
#
repo_path=''
if sed 's/#.*$//' /etc/portage/make.conf |
		grep -Fq -- 'PORTDIR='
then
	warn "PORTDIR is set in /etc/portage/make.conf - please remove this" \
		"override to ensure correct operation"
	repo_path="$( portageq get_repo_path '/' gentoo )" || :
	if [ -n "${repo_path:-}" ]; then
		if ! sed 's/#.*$//' /etc/portage/make.conf |
				grep -q "PORTDIR=['\"]\?${repo_path%/}/\?['\"]/?\s*$"
		then
			die "portageq and /etc/portage/make.conf disagree about the" \
				"location of the default repo"
		fi
	fi
	repo_path=''
fi

# Let's symlink the actual location back regardless...
#
repo_name=''
: $(( created = 0 )) || :
for repo_name in $( portageq get_repos '/' ); do
	if ! [ -s "/etc/portage/repos.conf/${repo_name}.conf" ]; then
		warn "repo definition '${repo_name}.conf' is missing"
	else
		repo_path="$( # <- Syntax
				grep -i '^\s*location\s*=\s*' \
						"/etc/portage/repos.conf/${repo_name}.conf" |
					cut -d'=' -f 2- |
					awk '{print $1}' |
					tail -n 1
			)" || :
		if [ -z "${repo_path:-}" ]; then
			warn "Could not read 'location' from '${repo_name}.conf'"
		elif ! [ -d "${repo_path}" ]; then
			warn "location '${repo_path}' from '${repo_name}.conf' doesn't" \
				"exist"
		elif ! [ "${repo_path#"/var/db/repo/"}" = "${repo_name}" ]; then
			if [ -e "/var/db/repo/${repo_name}" ]; then
				warn "location '${repo_path}' is not in a default location," \
					"but '/var/db/repo/${repo_name}' already exists"
			else
				warn "Creating compatibility symlink" \
					"'/var/db/repo/${repo_name}' with target '${repo_path}'" \
					"..."
				mkdir -p /var/db/repo
				ln -s "${repo_path}" "/var/db/repo/${repo_name}"
				: $(( created = 1 )) || :
			fi
		fi
	fi
done
if [ $(( created )) -eq 1 ]; then
	print "/var/db/repo contents:"
	# shellcheck disable=SC2010
	ls -l /var/db/repo/ | grep -v '^total ' | while read -r repo_path; do
		print "  ${repo_path}"
	done
fi
unset created repo_path repo_name

# The host repository configuration may have changed the effective Portage
# settings since the early libdir probe.
invalidate_portage_env_cache

# Pre-load keys...
ensure_portage_env_cache || die 'Unable to initialise Portage environment cache'

print "Initial environment CFLAGS are \"${CFLAGS:-}\""
initial_portage_cflags="$( get_portage_envvar 'CFLAGS' )" ||
	die 'Unable to resolve initial Portage CFLAGS'
print "Initial portage CFLAGS are \"${initial_portage_cflags}\""
unset initial_portage_cflags

if [ -f /etc/env.d/50baselayout ] && [ -s /etc/env.d/50baselayout ]; then
	changed=0
	if ! grep -q -- 'PATH.*[":]/sbin[":]' /etc/env.d/50baselayout; then
		sed -e '/PATH/s|:/opt/bin"|:/sbin:/opt/bin"|' \
			-i /etc/env.d/50baselayout
		changed=1
	fi
	if ! grep -q -- 'PATH.*[":]/bin[":]' /etc/env.d/50baselayout; then
		sed -e '/PATH/s|:/opt/bin"|:/bin:/opt/bin"|' \
			-i /etc/env.d/50baselayout
		changed=1
	fi
	if [ $(( changed )) -eq 1 ]; then
		cp /etc/ld.so.conf /etc/ld.so.conf.saved
		LC_ALL='C' env-update || :
		mv /etc/ld.so.conf.saved /etc/ld.so.conf
	fi
	unset changed
fi

# As-of 17/02/2026 (eaffbac), dev-libs/elfutils installs an
# /etc/profile/debuginfod.sh which triggers an 'unbound variable' error when
# /etc/profile is sourced with 'set -u'.
#
find /etc/profile.d/ -name 'debuginfod.*' -type f -delete

# shellcheck disable=SC1091
[ -s /etc/profile ] && . /etc/profile

[ -n "${environment_filter:-}" ] ||
	die "'environment_filter' not inherited from docker environment"

if printf '%s' " ${*:-} " | grep -Fq -- ' --verbose-build '; then
	parallel='--jobs=1 --quiet-build=n'
else
	if [ -n "${JOBS:-}" ]; then
		case "${JOBS}" in
			0|1)
				parallel=''
				;;
			'*')
				parallel='--jobs'
				;;
			[0-9]*)
				parallel="--jobs=${JOBS}"
				;;
			*)
				parallel="--jobs=${DEFAULT_JOBS}"
				;;
		esac
	else
		parallel="--jobs=${DEFAULT_JOBS}"
	fi
fi

if echo "${MAXLOAD:-}" | grep -q -- '^0'; then
	# Assume NO_LOAD_LIMITS has been specified...
	parallel='--jobs'
else
	# MAXLOAD is either non-zero, or unset (in which case we'll default to
	# DEFAULT_MAXLOAD)
	parallel="${parallel:+"${parallel} "}--load-average=${MAXLOAD:-"${DEFAULT_MAXLOAD}"}"
fi

# Specify our installation ROOT...
#
service_root='/build'

COLLISION_IGNORE="$( echo "${COLLISION_IGNORE:-"/lib/modules/*"}
		/bin/cpio
		/etc/env.d/04gcc-*
		/etc/env.d/gcc/config-*
		/usr/bin/awk
		/usr/bin/bc
		/usr/bin/dc
		/usr/bin/lexx
		/usr/bin/ninja
		/usr/bin/yacc
		/usr/lib/locale/locale-archive
		/var/lib/portage/home/*
		${service_root}/bin/*
		${service_root}/etc/php/*/ext-active/*
		${service_root}/sbin/*
		${service_root}/usr/bin/*
		${service_root}/usr/share/*/*
		${service_root}/var/lib/*/*
	" | xargs -r )"
export COLLISION_IGNORE

post_pkgs='' post_use='' python_targets="${python_default_targets:-}" rc=0
for arg in "${@}"; do
	#print "Read argument '${arg}'"

	shift
	case "${arg}" in
		--post-pkgs=*)
			post_pkgs="$( # <- Syntax
					printf '%s' "${arg}" | sed -z 's/^[^=]*=//' | tr -d '\n'
				)"
			continue
			;;
		--post-use=*)
			post_use="$( # <- Syntax
					printf '%s' "${arg}" | sed -z 's/^[^=]*=//' | tr -d '\n'
				)"
			continue
			;;
		--python-target=*|--python-targets=*)
			python_targets="$( # <- Syntax
					printf '%s' "${arg}" | sed -z 's/^[^=]*=//' | tr -d '\n'
				)"
			continue
			;;
		--verbose-build)
			continue
			;;
		--with-use=*)
			warn "Option '--with-use' is not valid during initial build stage"
			continue
			;;
		*)
			set -- "${@}" "${arg}"
			;;
	esac
done
print "'python_targets' is '${python_targets:-}'"

# We currently support four methods of portage configuration override:
#
#  /etc/portage/[.]?<conf>.override replaces /etc/portage/<conf>
#  /etc/portage/[.]?<conf>.header.override prepended to /etc/portage/<conf>
#  /etc/portage/[.]?<conf>.override/file replaces /etc/portage/<conf>/file
#  /etc/portage/[.]?<conf>.override/file.header prepended to
#    /etc/portage/<conf>/file
#
# ... others may be added as necessary.
#
override='' target='' override_dir='' target_dir='' override_file=''
find '/etc/portage/' \
		-mindepth 1 -maxdepth 1 \
		-name '*.override' \
		-print |
	while read -r override
do
	if [ -f "${override}" ]; then
		[ -s "${override}" ] || continue

		target="$( dirname "${override}" )/$( #<- Syntax
				basename "${override}" |
					sed 's/^\.// ; s/\.override$//'
			)"

		if [ $(( debug )) -ne 0 ] && [ -e "${target}" ]; then
			warn "'${override}' will update or replace '${target%".header"}'" \
				"..."
		fi

		if [ "${target%".header"}" = "${target}" ]; then
			# File '${target}' does *not* end in '.header' ...
			target_dir="$( dirname "${target}" )"
			override_file="$( basename "${target}" )"
			[ -d "${target_dir}" ] ||
				mkdir -p "${target_dir}"
			if [ -f "${target_dir}/${override_file}" ]; then
				if diff -q \
						"${override}" \
						"${target_dir}/${override_file}" \
							>/dev/null 2>&1
				then
					print "Original file '${target_dir}/${override_file}'" \
						"and replacement '${override}' are identical, skipping"
					continue
				fi
				info "Overwriting file '${target_dir}/${override_file}' with" \
					"'${override}' from host ..."
			elif [ -e "${target_dir}/${override_file}" ]; then
				warn "Replacing non-file object" \
					"'${target_dir}/${override_file}' with file" \
					"'${override}' ..."
			else
				print "Adding '${override}' as new file" \
					"'${target_dir}/${override_file}' ..."
			fi
			[ -e "${target_dir}/${override_file}" ] &&
				rm -rf "${target_dir:?}/${override_file}"
			cp -a "${override}" "${target_dir}/${override_file}" ||
				die "File copy from '${override}' to" \
					"'${target_dir}/${override_file}' failed: ${?}"
		else  # [ "${target%".header"}" != "${target}" ]
			# File '${target}' *does* end in '.header' ...
			target_dir="$( dirname "${target}" )"
			override_file="$( basename "${target%".header"}" )"
			[ -d "${target_dir}" ] ||
				mkdir -p "${target_dir}"
			if ! [ -e "${target_dir}/${override_file}" ]; then
				warn "No pre-existing source file for header" \
					"'${override}', deploying as new file" \
					"'${target_dir}/${override_file}' ..."
				cp -a "${override}" \
						"${target_dir}/${override_file}" ||
					die "File copy from" \
						"'${override}' to" \
						"'${target_dir}/${override_file}' failed: ${?}"
			elif ! [ -f "${target_dir}/${override_file}" ]; then
				die "Could not append to '${target_dir}/${override_file}'," \
					"which exists but is not a file"
			else
				if ! cat "${override}" \
						"${target_dir}/${override_file}" > \
						"${target_dir}/${override_file}.new" &&
					mv "${target_dir}/${override_file}.new" \
							"${target_dir}/${override_file}"
				then
					die "Could not append" \
						"'${override}' to existing file" \
						"'${target_dir}/${override_file}': ${?}"
				fi
			fi
		fi
	else  # ! [ -f "${override}" ]
		override_dir="${override}"
		target_dir="$( dirname "${override_dir}" )/$(
				basename "${override_dir}" |
					sed 's/^.// ; s/\.override$//'
			)"

		if [ $(( debug )) -ne 0 ] && [ -e "${target_dir}" ]; then
			warn "Files deployed from '${override_dir}' will update or" \
				"replace files in '${target_dir}' ..."
		fi

		find "${override_dir}/" \
				-mindepth 1 -maxdepth 1 \
				-type f \
				-not -name '*.header' \
				-print |
			while read -r override_file
		do
			[ -s "${override_file}" ] || continue

			override_file="$( basename "${override_file}" )"
			[ -d "${target_dir}" ] ||
				mkdir -p "${target_dir}"
			if [ -f "${target_dir}/${override_file}" ]; then
				if diff -q \
						"${override_dir}/${override_file}" \
						"${target_dir}/${override_file}" \
							>/dev/null 2>&1
				then
					print "Original file '${target_dir}/${override_file}'" \
						"and replacement '${override_dir}/${override_file}'" \
						"are identical, skipping"
					continue
				fi
				info "Overwriting file '${target_dir}/${override_file}' with" \
					"'${override_dir}/${override_file}' from host ..."
			elif [ -e "${target_dir}/${override_file}" ]; then
				warn "Replacing non-file object" \
					"'${target_dir}/${override_file}' with file" \
					"'${override_dir}/${override_file}' ..."
			else
				print "Adding new file '${override_dir}/${override_file}' as" \
					"'${target_dir}/${override_file}' ..."
			fi
			[ -e "${target_dir}/${override_file}" ] &&
				rm -rf "${target_dir:?}/${override_file}"
			cp -a "${override_dir}/${override_file}" "${target_dir}/" ||
				die "File copy from '${override_dir}/${override_file}' to" \
					"'${target_dir}/' failed: ${?}"
		done  # override_file

		find "${override_dir}/" \
				-mindepth 1 -maxdepth 1 \
				-type f \
				-name '*.header' \
				-print |
			while read -r override_file
		do
			[ -s "${override_file}" ] || continue

			override_file="$( basename "${override_file%".header"}" )"
			[ -d "${target_dir}" ] ||
				mkdir -p "${target_dir}"
			if ! [ -e "${target_dir}/${override_file}" ]; then
				warn "No pre-existing source file for header" \
					"'${override_dir}/${override_file}.header', deploying as" \
					"new file ..."
				cp -a "${override_dir}/${override_file}.header" \
						"${target_dir}/${override_file}" ||
					die "File copy from" \
						"'${override_dir}/${override_file}.header' to" \
						"'${target_dir}/${override_file}' failed: ${?}"
			elif ! [ -f "${target_dir}/${override_file}" ]; then
				die "Could not append to '${target_dir}/${override_file}'," \
					"which exists but is not a file"
			else
				if ! cat "${override_dir}/${override_file}.header" \
						"${target_dir}/${override_file}" > \
						"${target_dir}/${override_file}.new" &&
					mv "${target_dir}/${override_file}.new" \
							"${target_dir}/${override_file}"
				then
					die "Could not append" \
						"'${override_dir}/${override_file}.header' to" \
						"existing file '${target_dir}/${override_file}': ${?}"
				fi
			fi
		done  # override_file
	fi # if ! [ -f "${override}" ]
done  # override
unset target_dir override_dir override

# FIXME: Is the 'package' qualifier too restrictive?
find '/etc/portage/' \
		-mindepth 1 -maxdepth 1 \
		-type f \
		\( \
			-name "package.*.${ARCH:-"${arch}"}" \
			-or \
			-name ".package.*.${ARCH:-"${arch}"}" \
		\) \
		-print |
	while read -r override_file
do
	[ -s "${override_file}" ] || continue

	target="$( dirname "${override_file}" )/$(
			basename "${override_file}" |
				sed 's/^.//'
		)"
	mkdir -p "${target%".${ARCH:-"${arch}"}"}"
	print "Redeploying file '${override_file}' as" \
		"'${target%".${ARCH:-"${arch}"}"}/$( basename "${target}" )"
	# override_file is likely a mountpoint, so don't try to 'mv' it ...
	cat "${override_file}" > \
			"${target%".${ARCH:-"${arch}"}"}/$( basename "${target}" )" ||
		die "copy failed from '${override_file}' to" \
			"'${target%".${ARCH:-"${arch}"}"}/$( basename "${target}" )"
done
unset override_file target

#warn >&2 "Inherited USE flags: '${USE:-}'"

# post_use should be based on the original USE flags, without --with-use
# additions...
# (... even though we're not using those here!)
#
if [ -n "${post_use:-}" ]; then
	if ! printf ' %s ' "${post_use:-}" | grep -Fq -- ' -* '; then
		post_use="${USE:+"${USE} "}${post_use:-}"
	fi
else
	post_use="${USE:-}"
fi
if [ -n "${use_essential:-}" ]; then
	if ! echo "${post_use:-}" |
			grep -Fq -- "${use_essential}"
	then
		post_use="${use_essential}${post_use:+" ${post_use}"}"
	fi
fi

# At the point we're executed, we expect to be in a stage3 with appropriate
# repositories mounted...
#
[ -s "${stage3_flags_file}" ] ||
	die "'${stage3_flags_file}' is missing or empty"
[ -d /etc/portage ] ||
	die "'/etc/portage' is missing or not a directory"
[ -s /etc/portage/package.use ] || [ -d /etc/portage/package.use ] ||
	die "'/etc/portage/package.use' is missing"
default_repo_dir="$( portageq get_repo_path '/' gentoo )" || :
[ -d "${default_repo_dir:-}" ] ||
	die "default repo ('gentoo') directory '${default_repo_dir:-}' is missing"
unset default_repo_dir
[ -s /etc/locale.gen ] ||
	warn "'/etc/locale.gen' is missing or empty"
# shellcheck disable=SC2153
if ! [ -s "${PKGDIR}"/Packages ] || ! [ -d "${PKGDIR}"/virtual ]; then
	warn "'${PKGDIR}/Packages' or '${PKGDIR}/virtual' are missing - package" \
		"cache appears uninitialised or invalid"
fi

env | grep -F -- 'DIR=' | cut -d'=' -f 2- | while read -r d; do
	# Inherited environment values are appearing quoted, which is non-standard
	d="${d#'"'}" ; d="${d%'"'}"

	if ! [ -d "${d}" ]; then
		warn "Creating missing directory '${d}' ..."
		mkdir -p "${d}" || die "mkdir() on '${d}' failed: ${?}"
	fi
	if ! portage_can_write_directory "${d}"; then
		warn "Resetting permissions on '${d}' ..."
		if chgrp portage "${d}" 2>/dev/null; then
			if ! chmod ug+rwx "${d}"; then
				warn "Unable to set group-write permissions on '${d}'"
			fi
		else
			if ! chmod ugo+rwx "${d}"; then
				warn "Unable to set world-write permissions on '${d}'"
			fi
		fi
		portage_can_write_directory "${d}" ||
			die "Directory '${d}' is not writable by the 'portage' user"
	fi
done

validate_pkgdir_metadata ||
	die "Failed to validate metadata for PKGDIR '${PKGDIR}'"

touch "${PKGDIR}/Packages" ||
	die "Unable to write to file '${PKGDIR}/Packages': ${?}"
configure_pkgdir_seed

get_stage3 --cache-only
info="$( # <- Syntax
		eval "export $( get_stage3 USE )"
		eval "export $( get_stage3 PYTHON_SINGLE_TARGET )"
		eval "export $( get_stage3 PYTHON_TARGETS )"
		eval "$( # <- Syntax
				resolve_python_flags \
					"${USE}" \
					"${PYTHON_SINGLE_TARGET}" \
					"${PYTHON_TARGETS}"
			)"
		invalidate_portage_env_cache
		report_portage_environment
	)"
output
output
output 'Resolved build variables for stage3:'
output '-----------------------------------'
output
printf '%s\n' "${info}"
output
unset info

# Report stage3 tool versions (because some are masked from the arm64 stage3!)
#
file=''
for file in /lib*/libc.so.6; do
	output '%4s: ' 'libc'
	"${file}" 2>&1 | head -n 1 || :
done
unset file
output '%4s: ' 'gcc'
gcc --version 2>&1 | head -n 1 || :
output '%4s: ' 'ld'
ld --version 2>&1 | head -n 1 || :
output

# We should *definitely* have this...
package='virtual/libc'
opts='--tree'
if printf ' %s ' "${*}" | grep -Fq -- ' --nodeps '; then
	opts=''
fi

# Try to silence '!!! You have no world file.' output...
touch "${ROOT:-}"/var/lib/portage/world >/dev/null 2>&1 || :
if ! [ -s "${ROOT:-}"/var/lib/portage/world ]; then
	printf '%s\n' 'sys-apps/baselayout' > "${ROOT:-}"/var/lib/portage/world \
		2>/dev/null
fi

LC_ALL='C' eselect --colour=yes profile list | grep -- 'stable'
LC_ALL='C' eselect --colour=yes profile set "${DEFAULT_PROFILE}" # 2>/dev/null
info "Selected profile '$( # <- Syntax
		LC_ALL='C' eselect --colour=yes profile show |
			tail -n 1 |
			sed 's/\s\+//'
	)'"

LC_ALL='C' emaint --fix binhost

# Show all news in one go at the end of the process, but mark it read now to
# prevent emerge from reporting pending-news notices in the meantime.
LC_ALL='C' eselect --colour=no news read >/dev/null 2>&1

#set -o xtrace

# Until we've rebuilt sys-devel/gcc ourselves, we can't rely on having
# 'graphite' functionality - therefore, we need to strip these flags to prevent
# build failures up to that point.
#
_o_CFLAGS='' _o_CXXFLAGS=''
_o_CGO_CFLAGS='' _o_CGO_CXXFLAGS=''
_o_FFLAGS='' _o_FCFLAGS='' _o_CGO_FFLAGS=''
_o_LDFLAGS='' _o_FLFLAGS='' _o_CGO_LDFLAGS=''
if [ -n "${CFLAGS:-}${CXXFLAGS:-}" ]; then
	if echo " ${CFLAGS:-} ${CXXFLAGS:-} " |
			grep -Eq -- '\s(-fgraphite|-floop-)'
	then
		_o_CFLAGS="${CFLAGS:-}"
		_o_CXXFLAGS="${CXXFLAGS:-}"
		_o_CGO_CFLAGS="${CGO_CFLAGS:-}"
		_o_CGO_CXXFLAGS="${CGO_CXXFLAGS:-}"
		_o_FFLAGS="${FFLAGS:-}"
		_o_FCFLAGS="${FCFLAGS:-}"
		_o_CGO_FFLAGS="${CGO_FFLAGS:-}"
		_o_LDFLAGS="${LDFLAGS:-}"
		_o_CGO_LDFLAGS="${CGO_LDFLAGS:-}"
		_o_FLFLAGS="${FLFLAGS:-}"
		eval "$( # <- Syntax
				filter_toolchain_flags --env-only \
					-fgraphite -fgraphite-identity \
					-floop-nest-optimize -floop-parallelize-all
			)" || :
	fi
fi

# As-of sys-libs/zlib-1.2.11-r3, zlib builds without error but then the portage
# merge process aborts with 'unable to read SONAME from libz.so' in src_install
#
# To try to work around this, snapshot the current stage3 version...
#quickpkg --include-config y --include-unmodified-config y sys-libs/zlib

if portageq get_repos '/' | grep -Fq -- 'srcshelton'; then
	output
	output
	output " * Building linted 'sys-apps/gentoo-functions' package for" \
		"stage3 ..."
	(
		setenv USE="-* $( get_stage3 --values-only USE )"
		setenv FEATURES="$( # <- Syntax
				filter_features_flags 'clean' 'fail-clean' 'fakeroot'
			) -clean -fail-clean -fakeroot"

		pkgdir="$( LC_ALL='C' portageq pkgdir )"
		setenv PKGDIR="${PKGDIR:-"${pkgdir:-"/tmp"}"}/stages/stage3"
		unset pkgdir

		do_emerge --single-defaults 'sys-apps/gentoo-functions::srcshelton'
	)
fi

# pre-removal python sanity-checks
#
validate_python_installation "pre-remove"

(
	mkdir -p /var/lib/portage
	echo 'virtual/libc' > /var/lib/portage/world

	# We're only removing packages here, but different USE flag combinations
	# may affect dependencies...
	#
	setenv USE="-* $( get_stage3 --values-only USE ) -udev"
	setenv FEATURES="$( # <- Syntax
			filter_features_flags 'clean' 'fail-clean' 'fakeroot'
		) -clean -fail-clean -fakeroot"

	pkgdir="$( LC_ALL='C' portageq pkgdir )"
	setenv PKGDIR="${PKGDIR:-"${pkgdir:-"/tmp"}"}/stages/stage3"
	unset pkgdir

	# 'dhcpcd' is now built with USE='udev', and libmd needs 'split-usr'...
	#
	# ... and /usr/$(get_libdir)/libmd.so is being preserved.
	#
	# As-of 17/02/2026 (eaffbac), dev-libs/elfutils installs an
	# /etc/profile/debuginfod.sh which triggers an 'unbound variable' error
	# when /etc/profile is sourced with 'set -u', however we can't simply
	# rebuild without USE='debuginfod' as sys-devel/binutils now has
	# 'debuginfod' set by default, creaing a depenency violation without
	# rebuilding binutils too.
	#
	# sys-libs/zlib is a dependency of dev-libs/elfutils, and must be installed
	# first with 'split-usr' in order for dev-libs/elfutils to be
	# cross-filesystem linked.
	#
	# Put simply, enabling 'debuginfod' by default has entailed a lot more work
	# here to fix the consequences :(
	#
	(
		setenv FEATURES="$( # <- Syntax
				filter_features_flags --env-only 'preserve-libs'
			) -preserve-libs"
		setenv USE="-* $(
				get_stage3 --values-only USE
			) -bzip2 -debuginfod -libarchive -lzma -minizip -nls -pgo -plugins -utils -zstd"

		do_emerge --once-defaults \
			sys-libs/zlib
		do_emerge --once-defaults \
			app-crypt/libmd dev-libs/elfutils net-misc/dhcpcd \
			sys-devel/binutils

		# Keep readelf coherent with elfutils[-debuginfod], and make the old slot
		# eligible for depclean even if the stage3 pinned it in world.
		select_latest_binutils ||
			die "Unable to select the replacement binutils in ROOT '${ROOT:-"/"}'"
	)

	list='virtual/dev-manager virtual/tmpfiles'
	if LC_ALL='C' portageq get_repos '/' | grep -Fq -- 'srcshelton'; then
		list="${list:-} sys-apps/systemd-utils"
	fi
	if echo "${ARCH:-"${arch:-}"}" | grep -Fiq 'arm'; then
		# Give virtual/os-headers a chance to pull-in
		# sys-kernel/${os_headers_arch_flags}-headers by removing all
		# pre-existing headers packages...
		list="${list:-} virtual/os-headers sys-kernel/linux-headers"
	fi

	# To make the following output potentially clearer, attempt to remove any
	# masked packages which might exist in the image we're building from...
	#
	output
	output
	output " * Attempting to remove masked packages from stage3 ..."
	output

	# shellcheck disable=SC2086
	do_emerge --unmerge-defaults ${list} || :

	# virtual/udev-217-r3 pulled in by:
	#    sys-apps/hwids-20210613-r1 requires virtual/udev
	#    sys-fs/udev-init-scripts-34 requires >=virtual/udev-217
	#    virtual/dev-manager-0-r2 requires virtual/udev
	list="$( # <- Syntax
			{
				sed 's/#.*$//' /etc/portage/package.mask/* |
						grep -v -- 'gentoo-functions'

				sed 's/#.*$//' /etc/portage/package.mask/* |
						grep -Eow -- '((virtual|sys-fs)/)?e?udev' &&
					echo 'sys-apps/hwids sys-fs/udev-init-scripts'

				echo "<dev-lang/$( # <- Syntax
						echo "${python_default_targets}" |
							sed 's/3_/-3./' |
							sort -V |
							tail -n 1
					)"
			} |
				grep -Fv -- '::' |
				sort -V |
				xargs -r
		)"
	output
	output
	output "Package list: ${list}"
	output
	# shellcheck disable=SC2086
	do_emerge --depclean-defaults ${list} || :
)

# Restore virtual/os-headers before rebuilding Python: glibc's 'limits.h'
# includes 'linux/limits.h', which was removed with sys-kernel/linux-headers
# above...
(
	setenv USE="-* $( get_stage3 --values-only USE ) ${use_essential}"
	setenv FEATURES="$( # <- Syntax
			filter_features_flags 'clean' 'fail-clean' 'fakeroot'
		) -clean -fail-clean -fakeroot"

	pkgdir="$( LC_ALL='C' portageq pkgdir )"
	setenv PKGDIR="${PKGDIR:-"${pkgdir:-"/tmp"}"}/stages/stage3"
	unset pkgdir

	if echo " ${USE} " | grep -q -- ' cix '; then
		do_emerge --single-defaults sys-kernel/cix-headers
	#elif echo " ${USE} " | grep -q -- ' mixtile '; then
	#	do_emerge --single-defaults sys-kernel/mixtile-headers
	elif echo " ${USE} " | grep -q -- ' rockchip '; then
		do_emerge --single-defaults sys-kernel/rockchip-headers
	elif echo " ${USE}" | grep -q -- ' rpi[0-9-]'; then
		do_emerge --single-defaults sys-kernel/raspberrypi-headers
	fi

	do_emerge --single-defaults virtual/os-headers
)

# pre-rebuild python sanity-checks
#
validate_python_installation "pre-rebuild"

if [ $(( $(
			find /var/db/pkg/dev-lang/ \
					-mindepth 1 -maxdepth 1 \
					-type d \
					-name 'python-3.*' \
					-print |
				wc -l
		) )) -gt 1 ]
then
	output
	output " * Multiple python interpreters present, attempting rebuild for" \
		"'${python_default_targets%%" "*}' ..."
	output
	(
		# First, let's try to get a working 'qatom' for map_p_to_pn from
		# app-portage/portage-utils...
		export QA_XLINK_ALLOWED='*'
		setenv FEATURES="$( # <- Syntax
				filter_features_flags 'clean' 'fail-clean' 'preserve-libs'
			) -clean -fail-clean -preserve-libs"

		pkgdir="$( LC_ALL='C' portageq pkgdir )"
		setenv PKGDIR="${PKGDIR:-"${pkgdir:-"/tmp"}"}/stages/python"
		unset pkgdir

		setenv USE="-clang -openmp -qmanifest -static$( # <- Syntax
				flag=''
				if [ -n "${use_essential:-}" ]; then
					for flag in ${os_headers_arch_flags}; do
						if echo " ${use_essential} " | grep -qw -- "${flag}"
						then
							printf ' %s' "${flag}"
						fi
					done
				fi
			)"
		eval "$( filter_toolchain_flags --env-only -fopenmp )" || :

		do_emerge --once-defaults \
			app-portage/portage-utils || :
	)
	(
		export QA_XLINK_ALLOWED='*'
		setenv FEATURES="$( # <- Syntax
				filter_features_flags 'clean' 'fail-clean' 'preserve-libs'
			) -clean -fail-clean -preserve-libs"

		pkgdir="$( LC_ALL='C' portageq pkgdir )"
		setenv PKGDIR="${PKGDIR:-"${pkgdir:-"/tmp"}"}/stages/python"
		unset pkgdir

		set_python_rebuild_environment() {
			spre_targets="${1:-}"
			[ -n "${spre_targets:-}" ] ||
				die 'No Python targets specified for the rebuild environment'

			setenv USE "$( {
					echo "-* $( get_stage3 --values-only USE )$( # <- Syntax
							flag=''
							if [ -n "${use_essential:-}" ]; then
								for flag in ${os_headers_arch_flags}; do
									if echo " ${use_essential} " |
											grep -qw -- "${flag}"
									then
										printf ' %s' "${flag}"
									fi
								done
							fi
						) -udev split-usr" |
						xargs -rn 1 |
						grep -v \
							-e '^python_single_target_' \
							-e '^python_targets_'
					echo "python_single_target_${python_default_targets%%" "*}"
					for spre_target in ${spre_targets}; do
						echo "python_targets_${spre_target}"
					done
				} | xargs -r )"
			setenv PYTHON_SINGLE_TARGET="${python_default_targets%%" "*}"
			setenv PYTHON_TARGETS="${spre_targets}"

			# This should be implicit, given the above?
			eval "$( # <- Syntax
					resolve_python_flags \
						"${USE}" \
						"${python_default_targets%%" "*}" \
						"${spre_targets}"
				)"
			unset spre_target spre_targets
		}  # set_python_rebuild_environment

		set_python_rebuild_environment "${python_default_targets}"

		# FIXME: Nasty hack to avoid preserved libraries...
		# shellcheck disable=SC2046
		{
			rm -f /usr/"$(get_libdir)"/libuuid.so.1*
			rm -f /usr/lib/$(
					echo "${python_default_targets%%" "*}" | sed 's/_/./'
				)/lib-dynload/_uuid.cpython-*.so
		}

		do_emerge --once-defaults sys-apps/util-linux

		# A Portage process cannot safely remove the Python modules for the
		# interpreter it is itself running under.  Before the old target is
		# disabled, give Portage (and its dependency closure) both the installed
		# CPython targets and the requested targets.  The following emerge then
		# starts through python-exec with the requested interpreter and can safely
		# rebuild the old-target users without deleting its own live modules.
		python_bridge_targets="$( # <- Syntax
				{
					echo "${python_default_targets}"
					LC_ALL='C' portageq match / dev-lang/python |
						sed -n \
							's|^dev-lang/python-\([0-9][0-9]*\)\.\([0-9][0-9]*\).*|python\1_\2|p'
				} |
					xargs -rn 1 |
					sort -u |
					xargs -r
			)"
		if [ $(( $( echo "${python_bridge_targets}" | wc -w ) )) -gt 1 ]; then
			output
			output " * Bridging Portage across installed Python targets" \
				"'${python_bridge_targets}' ..."
			output

			python_bridge_use_mask='/etc/portage/profile/use.mask'
			python_bridge_use_mask_backup="${python_bridge_use_mask}.python-bridge.${$}"
			cp -p -- "${python_bridge_use_mask}" \
					"${python_bridge_use_mask_backup}" ||
				die "Failed to back up '${python_bridge_use_mask}' to" \
					"'${python_bridge_use_mask_backup}': ${?}"
			trap 'mv -f -- "${python_bridge_use_mask_backup}" "${python_bridge_use_mask}"' EXIT
			for python_bridge_target in ${python_bridge_targets}; do
				printf '\n-python_targets_%s\n' \
					"${python_bridge_target}" >>"${python_bridge_use_mask}"
			done

			set_python_rebuild_environment "${python_bridge_targets}"
			do_emerge --once-defaults sys-apps/portage

			mv -f -- "${python_bridge_use_mask_backup}" \
					"${python_bridge_use_mask}" ||
				die "Failed to restore '${python_bridge_use_mask_backup}' to" \
					"'${python_bridge_use_mask}': ${?}"
			trap - EXIT
			unset python_bridge_target python_bridge_use_mask_backup \
				python_bridge_use_mask

			set_python_rebuild_environment "${python_default_targets}"
		fi
		unset python_bridge_targets

		# python3_14 -> dev-lang/python:3.14
		python_pkg="dev-lang/$( # <- Syntax
				echo "${python_default_targets%%" "*}" |
					sed 's/3_/:3./'
			)"
		# shellcheck disable=SC2046,SC2086
		#	debug=1 \
		do_emerge --once-defaults "${python_pkg}" $(
				# The 20240605 arm64 stage3 image contains several outdated
				# pakages which no longer exist in the portage tree :(
				#
				grep -- 'python_[^ ]*target' \
						"${ROOT:-}"/var/db/pkg/*/*/USE |
					grep -v "_${python_default_targets%%" "*}" |
					grep -- '_python3_' |
					grep -v 'backports' |
					cut -d':' -f 1 |
					rev |
					cut -d'/' -f 2-3 |
					rev |
					map_p_to_pn |
					xargs -r
			)
		unset python_pkg

		list="$( # <- Syntax
				{
					echo "<dev-lang/$(
						echo "${python_default_targets}" |
							sed 's/3_/-3./' |
							sort -V |
							tail -n 1
					)"
					grep -- 'python_[^ ]*target' \
							"${ROOT:-}"/var/db/pkg/*/*/USE |
						grep -v "_${python_default_targets%%" "*}" |
						grep -- '_python3_' |
						grep -- 'backports' |
						cut -d':' -f 1 |
						rev |
						cut -d'/' -f 2-3 |
						rev |
						map_p_to_pn |
						xargs -r
				} |
					grep -Fv -- '::' |
					sort -V |
					xargs -r
			)"

		output "Package list: ${list}"
		output
		# shellcheck disable=SC2086
		do_emerge --depclean-defaults ${list} || :

		do_emerge --preserved-defaults '@preserved-rebuild'
	)
fi

# post-rebuild python sanity-checks
#
validate_python_installation "post-rebuild"

output
output
output " * Building 'sys-apps/fakeroot' package for stage3 ..."
(
	setenv USE="-* $( get_stage3 --values-only USE )"
	setenv FEATURES="$( # <- Syntax
			filter_features_flags 'clean' 'fail-clean' 'fakeroot'
		) -clean -fail-clean -fakeroot"

	pkgdir="$( LC_ALL='C' portageq pkgdir )"
	setenv PKGDIR="${PKGDIR:-"${pkgdir:-"/tmp"}"}/stages/stage3"
	unset pkgdir

	do_emerge --single-defaults sys-apps/fakeroot
)
setenv FEATURES="$( # <- Syntax
		filter_features_flags 'clean' 'fail-clean' 'fakeroot' 'preserve-libs'
	) -clean -fail-clean fakeroot -preserve-libs"

export QA_XLINK_ALLOWED='*'

output
output
output " * Building 'sys-apps/portage' package for stage3 (in case of" \
	"downgrades) ..."
(
	setenv USE="-* $( get_stage3 --values-only USE ) ${use_essential}"

	pkgdir="$( LC_ALL='C' portageq pkgdir )"
	setenv PKGDIR="${PKGDIR:-"${pkgdir:-"/tmp"}"}/stages/stage3"
	unset pkgdir

	setenv PYTHON_TARGETS="${python_default_targets}"
	setenv PYTHON_SINGLE_TARGET="${python_default_targets%%" "*}"

	do_emerge --single-defaults 'sys-apps/portage'
)

do_emerge --unmerge-defaults 'virtual/perl-*' || :

# We need to leave the system in a similar state to before we started, so build
# ithreads packages first, then reinstall the previous packages without
# ithreads
#
ithreads=''
for ithreads in 'ithreads' ''; do
	output
	output
	output " * Building 'dev-lang/perl' package (with$( # <- Syntax
			usex ithreads '' 'out'
		) ithreads) for stage3 ..."
	(
		setenv USE="$( # <- Syntax
				echo "-* berkdb gdbm $( # <- Syntax
							usex ithreads 'perl_features_ithreads ' ''
						)$( get_stage3 --values-only USE )$( # <- Syntax
							usex ithreads '' ' -perl_features_ithreads'
						) " |
					sed "s/ $( # <- Syntax
							usex ithreads '-' ''
						)perl_features_ithreads / /g" |
					xargs -rn 1 |
					sort -u |
					xargs -r
			)"
		setenv PERL_FEATURES="${ithreads:-}"

		pkgdir="$( LC_ALL='C' portageq pkgdir )"
		setenv PKGDIR="${PKGDIR:-"${pkgdir:-"/tmp"}"}/stages/stage3"
		unset pkgdir

		# shellcheck disable=SC2046
		do_emerge --single-defaults dev-lang/perl dev-perl/libintl-perl $(
				grep -lw 'perl_features_ithreads' \
						"${ROOT:-}"/var/db/pkg/*/*/IUSE |
					rev |
					cut -d'/' -f 2-3 |
					rev |
					sed 's/^/>=/' |
					xargs -r
			)
	)
done
unset ithreads usex


if ! [ -d "/usr/${CHOST}" ]; then
	output
	output
	output " * CHOST change detected - ensuring stage3 is up to date ..."

	# chost_change() {

	# This process may be fragile if there are updates available for installed
	# stage3 packages...
	(
		# Rebuilding with all active USE flags pulls in additional flags (and
		# packages) which weren't previously set :(
		#
		# The intent, however, is to rebuild as closely to the original stage3
		# state as possible.
		#
		# ('livecd' for patched busybox)
		setenv USE="-* livecd nptl $( get_stage3 --values-only USE )"

		pkgdir="$( LC_ALL='C' portageq pkgdir )"
		setenv PKGDIR="${PKGDIR:-"${pkgdir:-"/tmp"}"}/stages/stage3"
		unset pkgdir

		do_emerge --chost-defaults '@system' '@world'
	)
	# For some reason, after dealing with /usr/sbin being a symlink to
	# /usr/bin, the resultant /usr/sbin/etc-update isn't found when this
	# following line is encountered, despite both elements still appearing in
	# $PATH...
	LC_ALL='C' /usr/sbin/etc-update --quiet --preen
	find /etc/ -type f -regex '.*\._\(cfg\|mrg\)[0-9]+_.*' -delete

	output
	output
	output " * CHOST change detected - building stage3 compiler suite ..."

	oldchost="$( # <- Syntax
			find /usr \
					-mindepth 1 \
					-maxdepth 1 \
					-type d \
					-name '*-*-*' \
					-exec basename {} ';' |
				head -n 1
		)"
	for pkg in 'sys-devel/binutils' 'sys-devel/gcc' 'sys-libs/glibc'; do
		(
			setenv USE="-* nptl $( get_stage3 --values-only USE )"

			pkgdir="$( LC_ALL='C' portageq pkgdir )"
			setenv PKGDIR="${PKGDIR:-"${pkgdir:-"/tmp"}"}/stages/stage3"
			unset pkgdir

			do_emerge --single-defaults "${pkg}"
		)
		# For some reason, after dealing with /usr/sbin being a symlink to
		# /usr/bin, the resultant /usr/sbin/etc-update isn't found when this
		# following line is encountered, despite both elements still appearing
		# in $PATH...
		LC_ALL='C' /usr/sbin/etc-update --quiet --preen
		find /etc/ -type f -regex '.*\._\(cfg\|mrg\)[0-9]+_.*' -delete
		case "${pkg}" in
			*binutils*)
				binutils-config -l 2>/dev/null || :
				binutils-config 1 2>/dev/null || :
				;;
			*gcc*)
				gcc-config -l 2>/dev/null || :
				gcc-config 1 2>/dev/null || :
				;;
		esac
		# shellcheck disable=SC1091
		[ -s /etc/profile ] && { . /etc/profile || : ; }
	done
	unset pkg

	rm -r "/usr/${oldchost:?}" "/usr/bin/${oldchost:?}"*
	grep -l -- "${oldchost}" /etc/env.d/0*gcc* /etc/env.d/0*binutils* |
		xargs -r rm
	find /etc/env.d/ -name "*${oldchost}*" -delete
	LC_ALL='C' env-update || :
	binutils-config 1 2>/dev/null || :
	gcc-config 1 2>/dev/null || :
	# shellcheck disable=SC1091
	[ -s /etc/profile ] && . /etc/profile
	output
	output
	output " * Switched from CHOST '${oldchost}' to '${CHOST}'":
	#ls -lAR /etc/env.d/
	#grep -HR --colour -- '^.*$' /etc/env.d/
	#binutils-config -l
	#gcc-config -l

	#for pkg in 'dev-libs/libgpg-error' 'dev-build/libtool'; do
	# shellcheck disable=SC2041
	for pkg in 'dev-build/libtool'; do
		(
			setenv USE="-* $( get_stage3 --values-only USE )"

			pkgdir="$( LC_ALL='C' portageq pkgdir )"
			setenv PKGDIR="${PKGDIR:-"${pkgdir:-"/tmp"}"}/stages/stage3"
			unset pkgdir

			do_emerge --single-defaults "${pkg}"
		)
		# For some reason, after dealing with /usr/sbin being a symlink to
		# /usr/bin, the resultant /usr/sbin/etc-update isn't found when this
		# following line is encountered, despite both elements still appearing
		# in $PATH...
		LC_ALL='C' /usr/sbin/etc-update --quiet --preen
		find /etc/ -type f -regex '.*\._\(cfg\|mrg\)[0-9]+_.*' -delete
	done
	unset pkg
	[ -x /usr/sbin/fix_libtool_files.sh ] &&
		/usr/sbin/fix_libtool_files.sh "$( gcc -dumpversion )" \
			--oldarch "${oldchost}"

	(
		setenv USE="-* nptl $( get_stage3 --values-only USE )"

		pkgdir="$( LC_ALL='C' portageq pkgdir )"
		setenv PKGDIR="${PKGDIR:-"${pkgdir:-"/tmp"}"}/stages/stage3"
		unset pkgdir

		# clashing USE flags can't be resolved with current level of
		# command-line fine-grained package flag control :(
		exclude='sys-apps/coreutils sys-apps/net-tools sys-apps/util-linux sys-process/procps sys-apps/shadow'

		do_emerge --once-defaults --exclude "${exclude}" dev-libs/libgpg-error
		#ls -l "/usr/bin/${CHOST}-gpg-error-config"
		#cat /var/db/pkg/dev-libs/libgpg-error*/CONTENTS

		# shellcheck disable=SC2012,SC2046
		do_emerge --preserved-defaults --exclude "${exclude}" $(
					for object in \
							"/usr/bin/${oldchost}-"* \
							"/usr/include/${oldchost}" \
							/usr/lib/llvm/*/bin/"${oldchost}"-*
					do
						if [ -e "${object}" ]; then
							printf '%s ' "${object}"
						fi
					done
				)dev-lang/perl ">=$( # <- Syntax
						ls /var/db/pkg/dev-lang/python-3* -1d |
							cut -d'/' -f 5-6 |
							sort -V |
							head -n 1
					)" '@preserved-rebuild'
	)
	validate_python_installation "CHOST change"

	#if LC_ALL='C' eselect --colour=yes news read new |
	#		grep -Fv -- 'No news is good news.'
	#then
	#	printf '\n---\n\n'
	#fi

	# For some reason, after dealing with /usr/sbin being a symlink to
	# /usr/bin, the resultant /usr/sbin/etc-update isn't found when this
	# following line is encountered, despite both elements still appearing in
	# $PATH...
	LC_ALL='C' /usr/sbin/etc-update --quiet --preen
	find /etc/ -type f -regex '.*\._\(cfg\|mrg\)[0-9]+_.*' -delete

	# }  # chost_change
fi

output
output
output " * Installing stage3 prerequisites to allow for working 'split-usr'" \
	"setups ..."

(
	pkgdir="$( LC_ALL='C' portageq pkgdir )"
	setenv PKGDIR="${PKGDIR:-"${pkgdir:-"/tmp"}"}/stages/stage3"
	unset pkgdir

	# There's something weird happening with sys-libs/pam - if it's built
	# separately (albeit on our split-usr capable image) then everything works.
	# If the exact same package is built below, all of the shared objects end
	# up being linked to /usr/$(get_libdir)/libpam.so.0 which then (correctly)
	# triggers a QA violation.
	#
	# We also want to get a version of sys-libs/libxcrypt with libraries on the
	# root filesystem, but can't remove it entirely without a binpkg already
	# existing, as sys-libs/libxcrypt requires dev-lang/perl to build, whilst
	# perl is dynamically linked to libcrypt.so, and so won't start without
	# the library being present.
	#
	# Update: ... but on a fresh ARM64 system, removing sys-libs/libxcrypt as
	#         below without a pre-built alternative prevents perl from being
	#         able to be used, which in turn prevents the building of the
	#         replacement sys-libs/libxcrypt - so let's build a binary package
	#         first.
	#
	# libxcrypt-4.4.38-r1 blocks man-pages older than 6.16-r1 because both
	# packages otherwise install some of the same manual pages.  Include
	# man-pages in the same transaction so Portage can upgrade an older stage3
	# copy before merging libxcrypt instead of reporting an unsatisfied blocker.
	#
	# shellcheck disable=SC2046
	(
		setenv USE='-gmp -nls ssl'
		do_emerge --single-defaults sys-apps/man-pages sys-libs/libxcrypt
	)
	do_emerge --unmerge-defaults sys-libs/pam sys-libs/libxcrypt
	rmdir -p --ignore-fail-on-non-empty /usr/lib*/security/pam_filter || :

	# shellcheck disable=SC2046
	(
		# sys-libs/glibc and sys-devel/gcc are now required to have the same
		# 'cet' USE flag state, and upstream builds force this flag on for
		# amd64 - so we either build both here (which is non-ideal for a
		# throw-away package given how long sys-devel/gcc takes to build), add
		# USE='cet' or exclude glibc.
		#
		setenv USE="-debuginfod -gmp -libarchive -nls asm cet ssl$( # <- Syntax
				flag=''
				if [ -n "${use_essential:-}" ]; then
					for flag in ${os_headers_arch_flags}; do
						if echo " ${use_essential} " | grep -qw -- "${flag}"
						then
							printf ' %s' "${flag}"
						fi
					done
				fi
			)"
		do_emerge --single-defaults sys-libs/libxcrypt

		# app-arch/zstd is failing here because it can't find dev-build/ninja,
		# which does indeed not appear to be being pulled-in, despite being
		# explicitly required in the inherited eclasses and even when added
		# explicitly in the ebuild...
		#
		do_emerge --single-defaults dev-build/libtool dev-build/ninja \
			sys-libs/pam sys-devel/binutils $(
				# sys-devel/gcc is a special case with a conditional
				# gen_usr_ldscript call...
				#
				# ... and sys-libs/glibc and sys-devel/gcc are now required to
				# have the same 'cet' USE flag - see above.
				#
				# N.B. Using 'grep -lm 1' and so not having to read the whole
				#      file where there is no match is about twice as fast as
				#      finding the 'inherit' line only and then checking for
				#      'usr-ldscript' but having to invoke 'sed', 'grep', and
				#      'cut' (with a cold cache)
				{
					grep -lm 1 '^inherit[^#]\+usr-ldscript' \
							"$( portageq vdb_path )"/*/*/*.ebuild |
						rev |
						cut -d'/' -f 3,4 |
						rev
					if LC_ALL='C' portageq get_repos '/' |
							grep -Fq -- 'srcshelton'
					then
						grep -lm 1 '^inherit[^#]\+usr-ldscript' "$( # <- Syntax
										portageq get_repo_path '/' srcshelton
									)"/*/*/*.ebuild |
							rev |
							cut -d'/' -f 2,3 |
							rev
					fi
				} |
					sort |
					uniq |
					grep -Fxv 'sys-devel/gcc' |
					while read -r ebuild; do
						for file in "$( # <- Syntax
								portageq vdb_path
							)/${ebuild}"-*/CONTENTS
						do
							if [ -f "${file}" ]; then
								grep -Eqm 1 -- '(sym|obj) /lib(x?32|64)' \
										"${file}" ||
									echo "${ebuild}"
							fi
						done
					done
			)
	)

	output
	output
	output " * Rebuilding preserved dependencies, if any ..."
	do_emerge --preserved-defaults '@preserved-rebuild'
)

output
output
output " * Installing stage3 'sys-kernel/gentoo-sources' kernel source" \
	"package ..."

# Some packages require prepared kernel sources...
#
(
	setenv USE="-* symlink $( get_stage3 --values-only USE )"

	pkgdir="$( LC_ALL='C' portageq pkgdir )"
	setenv PKGDIR="${PKGDIR:-"${pkgdir:-"/tmp"}"}/stages/stage3"
	unset pkgdir

	if echo " ${use_essential}" | grep -q -- ' rpi[0-9-]'; then
			USE="${USE} ${use_essential}" \
		do_emerge --single-defaults sys-kernel/raspberrypi-headers
	fi
		USE="${USE} ${use_essential}" \
	do_emerge --single-defaults virtual/os-headers

		USE='-libarchive symlink' \
	do_emerge --single-defaults sys-kernel/gentoo-sources
)

output
output
output ' * Configuring stage3 kernel sources ...'
output

#pushd >/dev/null /usr/src/linux  # bash only
src_cwd="${PWD}"
cd /usr/src/linux/
make defconfig prepare
#popd >/dev/null  # bash only
cd "${src_cwd}"
unset src_cwd

# Certain @system packages incorrectly fail to find ROOT-installed
# dependencies, and so require prior package installation directly into the
# stage3 environment...
#
# (... and busybox is struggling with libxcrypt, so we'll throw that in here
# too!)
#
for pkg in \
		'sys-libs/libxcrypt' \
		'virtual/libcrypt' \
		'sys-libs/libcap' \
		'sys-process/audit' \
		'dev-perl/libintl-perl' \
		'dev-perl/Locale-gettext' \
		'dev-libs/libxml2' \
		'app-editors/vim' \
		'app-admin/eselect' \
		'sys-apps/gawk' \
		'app-alternatives/awk' \
		'sys-devel/gcc' \
		'app-crypt/libb2'
do
	output
	output
	output " * Building stage3 '${pkg}' package ..."

	(
		USE="-*$( # <- Syntax
				get_stage3 --values-only USE
				flag=''
				if [ -n "${use_essential:-}" ]; then
					for flag in ${os_headers_arch_flags}; do
						if echo " ${use_essential} " | grep -qw -- "${flag}"
						then
							printf ' %s' "${flag}"
						fi
					done
				fi
			)"
		USE="$( # <- Syntax
				echo "${USE}" |
					xargs -rn 1 |
					grep -v -e '^python_single_target_' -e 'python_targets_' |
					xargs -r
				echo "python_single_target_${python_default_targets%%" "*}"
				echo "python_targets_${python_default_targets%%" "*}"
			)"

		# This should be implicit, given the above?
		eval "$( # <- Syntax
				resolve_python_flags \
					"${USE}" \
					"${PYTHON_SINGLE_TARGET:-"${python_default_targets%%" "*}"}" \
					"${PYTHON_TARGETS:-"${python_default_targets}"}"
			)"

		# Add 'xml' to prevent an additional python install/rebuild for
		# sys-process/audit (which pulls-in dev-lang/python without USE='xml')
		# vs. dev-libs/libxml2 (which requires dev-lang/python[xml])
		#
		# shellcheck disable=SC2154
		USE="xml ${USE} ${use_essential_gcc}"

		# Requirement patched out for >=sys-devel/binutils-2.41
		#if [ "${arch}" = 'arm64' ]; then
		#	USE="gold ${USE}"
		#fi

		pkgdir="$( LC_ALL='C' portageq pkgdir )"
		setenv PKGDIR="${PKGDIR:-"${pkgdir:-"/tmp"}"}/stages/stage3"
		unset pkgdir

		case "${pkg}" in
			'dev-libs/libxml2')
				# Don't install previous versions of python or other
				# unnecessary pre-requisites.  N.B. USE='doc' should now be
				# filtered by get_stage3(), but the number of dev-texlive/*
				# packages pulled-in if this stays enabled is so large that we
				# will re-iterate the USE flag here to try to be certain...
				#
				# FIXME: Remove hard-coding of previous python targets
				# FIXME: Older python versions should now be masked...
				#
				#USE="${USE} -doc -lzma -python_targets_python3_10 -python_targets_python3_11 -python_targets_python3_12 -python_targets_python3_13"
				USE="${USE} -doc -lzma"
				;;
			'sys-devel/gcc')
				USE="${USE} -nls"
				;;
			'sys-libs/libcap')
				USE="${USE} -tools"
				;;
			'sys-process/audit')
				# sys-process/audit is the first package which can pull-in an
				# older python release, which causes preserved libraries...
				#
				# Update for python:3.12 - audit is not compatible, so disable
				# python support entirely
				# (This can't come through package.use as the environment USE
				#  flags set above override it)
				USE="${USE} -berkdb -ensurepip -gdbm -ncurses -python -readline -sqlite"
				;;
		esac
		setenv USE "${USE}"

		do_emerge --single-defaults "${pkg}"
	)
	#if LC_ALL='C' eselect --colour=yes news read new |
	#		grep -Fv -- 'No news is good news.'
	#then
	#	printf '\n---\n\n'
	#fi

	# For some reason, after dealing with /usr/sbin being a symlink to
	# /usr/bin, the resultant /usr/sbin/etc-update isn't found when this
	# following line is encountered, despite both elements still appearing in
	# $PATH...
	LC_ALL='C' /usr/sbin/etc-update --quiet --preen
	find /etc/ -type f -regex '.*\._\(cfg\|mrg\)[0-9]+_.*' -delete
done  # for pkg in ...
unset pkg

# Replaced by app-alternatives/awk ...
#LC_ALL='C' eselect awk set gawk || :

# Since we've rebuilt sys-devel/gcc, restore user-specified *FLAGS
#
cc_opt=''
for cc_opt in \
		CFLAGS CXXFLAGS \
		CGO_CFLAGS CGO_CXXFLAGS \
		FFLAGS FCFLAGS CGO_FFLAGS \
		LDFLAGS CGO_LDFLAGS FLFLAGS
do
	if [ -n "$( eval "echo \"\${_o_${cc_opt}:+\"set\"}\"" )" ]; then
		export "$( # <- Syntax
				eval echo "${cc_opt}=\"$( eval "echo \"\${_o_${cc_opt}}\"" )\""
			)"
	fi
done
unset _o_CFLAGS _o_CXXFLAGS _o_CGO_CFLAGS _o_CGO_CXXFLAGS \
	_o_FFLAGS _o_FCFLAGS _o_CGO_FFLAGS _o_LDFLAGS _o_CGO_LDFLAGS _o_FLFLAGS

# Now we can build our ROOT environment...
#
output
output
output ' * Creating build root ...'
output

rm "${stage3_flags_file}"

# (ARCH should now be safe)
export ARCH="${arch}"
unset -v arch

# Since sys-apps/portage-3.0.67, portage commands are much more strict about
# handling of ROOT != '/' ...
#
repo_name='' repo_path=''
if command -v portageq >/dev/null 2>&1; then
	for repo_name in $( portageq get_repos '/' ); do
		if repo_path="$( portageq get_repo_path '/' "${repo_name}" )"; then
			mkdir -p "${service_root}/$( dirname "${repo_path}" )"
			ln -s "${repo_path}" "${service_root}/${repo_path}"
		else
			die "Could not get path for repo '${repo_name}' in root '/': ${?}"
		fi
	done
fi
unset repo_path repo_name

setenv ROOT="${service_root}"
setenv SYSROOT="${ROOT}"
setenv PORTAGE_CONFIGROOT="${SYSROOT}"
invalidate_portage_env_cache

# Pre-load keys for new ROOT ...
ensure_portage_env_cache || die 'Unable to initialise target Portage environment cache'

# Relocate /usr/src/linux* to ${ROOT}/usr/src/ and symlink back to original
# location...
#
if [ ! -d "${ROOT}"/usr/src/linux ] || [ ! -L /usr/src/linux ]; then
	[ -d "${ROOT}"/usr/src ] && rm -r "${ROOT}"/usr/src
	mkdir -p "${ROOT}"/usr/src/
	mv /usr/src/linux* "${ROOT}"/usr/src/
	ln -s ../../"${ROOT}"/usr/src/linux /usr/src/
fi

# We could keep SYSROOT/PORTAGE_CONFIGROOT set to '/', but embedding the active
# configuration in the build-image feels like a better overall option...
#
mkdir -p "${SYSROOT}"/etc

# FIXME: Do we want to unconditionally copy everything across, or instead
#        select a minimal set here and rely on mounting the appropriate files
#        into the container?
#
cp -R /etc/portage "${SYSROOT}"/etc/
#f='' d=''
#for f in color.map make.conf suidctl.conf; do
#	cp /etc/portage/"${f}" "${SYSROOT}"/etc/portage/
#done
#for dir in profile repos.conf savedconfig; do
#	cp -R /etc/portage/"${d}" "${SYSROOT}"/etc/portage/
#done
#unset d f

[ -e "${SYSROOT}"/etc/portage/package.use ] ||
	die "Mirroring /etc/portage to '${SYSROOT}' failed"

mkdir -p "${ROOT}"/etc
cp /etc/etc-update.conf "${ROOT}"/etc/
cp /etc/group "${ROOT}"/etc/
cp /etc/passwd "${ROOT}"/etc/
cp /etc/locale.gen "${ROOT}"/etc/
cp /etc/timezone "${ROOT}"/etc/

path="${PATH}"
PATH="${PATH}:${ROOT}$( echo "${PATH}" | sed "s|:|:${ROOT}|g" )"
export PATH

if command -v env-update >/dev/null 2>&1; then
	cp /etc/ld.so.conf /etc/ld.so.conf.saved
	LC_ALL='C' env-update || :
	mv /etc/ld.so.conf.saved /etc/ld.so.conf
fi
file=''
for file in /etc/profile "${ROOT}"/etc/profile; do
	# shellcheck disable=SC1090,SC1091
	[ -s "${file}" ] && . "${file}"
done
unset file
output "Setting profile for architecture '${ARCH}'..."
LC_ALL='C' eselect --colour=yes profile set "${DEFAULT_PROFILE}" 2>&1 |
	grep -v -- 'Warning:' || :

#LC_ALL='C' emerge --check-news

# It seems we never actually defined USE if not passed-in externally, and yet
# somehow on amd64 gcc still gets 'nptl'.  On arm64, however, this doesn't
# happen and everything breaks :(
#
# Let's try to fix that...
#
# Update: 'nptl' USE flag now seems to have been removed from current ebuilds,
# but this can't do much harm...
#
setenv USE="nptl ${USE:+"${USE} "}${use_essential}"

# FIXME: Expose this somewhere?
features_libeudev=0
features_eudev=1

# Do we need to rebuild the root packages as well?
#
# This can be required if the upstream stage image is significantly old
# compared to the current portage tree...
#extra_root='/'

# sys-apps/help2man with USE 'nls' requires Locale-gettext, which depends
# on sys-apps/help2man;
#
# sys-libs/libcap can USE pam, which requires libcap;
#
# sys-apps/help2man requires dev-python/setuptools which must have been built
# with the same PYTHON_*TARGET* flags as are currently active...
#
# app-portage/elt-patches directly depends on app-arch/xz-utils, which
# indirectly depends on app-portage/elt-patches, so let's try to build the
# latter first in order to break this circular dependency;
#
# sys-process/audit depends on sys-libs/libcap-ng which only depends on
# virtual/os-headers and optional python packages.  However, portage
# hallucinates a dependency on sys-libs/glibc.  net-dns/libidn2 legitimately
# (r)depends on dev-libs/libunistring which has no declared dependencies, but
# portage also hallucinates a dependency on sys-libs/glibc which really
# (r)depends on net-dns/libidn2, and so forms an undeclared circular
# dependency :(
#
pkg_initial='sys-apps/fakeroot sys-libs/libcap sys-process/audit sys-apps/util-linux app-shells/bash sys-apps/help2man dev-perl/Locale-gettext sys-libs/libxcrypt virtual/libcrypt app-editors/vim'
# See above for 'xml'...
pkg_initial_use='-compress-xz -lzma -nls -pam -perl -python -su -unicode minimal no-xz-utils xml'
resolved_portage_use="$( get_portage_envvar USE )" ||
	die 'Unable to resolve Portage USE for initial packages'
if echo "${resolved_portage_use}" | grep -Eq -- '(^|[^-])graphite'; then
	pkg_initial_use="${pkg_initial_use} graphite"
fi
if echo "${resolved_portage_use}" | grep -Eq -- '(^|[^-])openmp'; then
	pkg_initial_use="${pkg_initial_use} openmp"
fi

pkg_exclude=''
if [ $(( features_eudev )) -eq 1 ]; then
	pkg_initial="${pkg_initial:+"${pkg_initial} "}sys-fs/eudev virtual/libudev"
	pkg_exclude="${pkg_exclude:+"${pkg_exclude} "}--exclude=sys-libs/libeudev"
elif [ $(( features_libeudev )) -eq 1 ]; then
	# libudev-251 and above require at least sys-fs/eudev-3.2.14, and aren't
	# supported by sys-libs/libeudev...
	pkg_initial="${pkg_initial:+"${pkg_initial} "}sys-libs/libeudev <virtual/libudev-251"
	pkg_exclude="${pkg_exclude:+"${pkg_exclude} "}--exclude=virtual/udev"
fi

if [ -n "${pkg_initial:-}" ]; then
	export python_targets PYTHON_SINGLE_TARGET PYTHON_TARGETS
	print "'python_targets' is '${python_targets:-}', 'PYTHON_SINGLE_TARGET'" \
		"is '${PYTHON_SINGLE_TARGET:-}', 'PYTHON_TARGETS' is" \
		"'${PYTHON_TARGETS:-}'"

	(
		# We need to include sys-devel/gcc flags here, otherwise portage has
		# developed a tendancy to want to reinstall it even if present and not
		# directly depended upon...
		USE="${pkg_initial_use}${use_essential:+" ${use_essential}"}${use_essential_gcc:+" ${use_essential_gcc}"}"
		if [ "${ROOT:-"/"}" = '/' ]; then
			if [ -z "${stage3_flags:-}" ]; then
				USE="${USE:+"${USE} "}$( get_stage3 --values-only USE )"
				PYTHON_SINGLE_TARGET="${PYTHON_SINGLE_TARGET:+"${PYTHON_SINGLE_TARGET} "}$( # <- Syntax
						get_stage3 --values-only PYTHON_SINGLE_TARGET
					)"
				PYTHON_TARGETS="${PYTHON_TARGETS:+"${PYTHON_TARGETS} "}$( #
						get_stage3 --values-only PYTHON_TARGETS
					)"
				eval "$( # <- Syntax
						resolve_python_flags \
								"${USE}" \
								"${PYTHON_SINGLE_TARGET}" \
								"${PYTHON_TARGETS}"
					)"
			fi
		else  # [ "${ROOT:-"/"}" != '/' ]; then
			print "'python_targets' is '${python_targets:-}'," \
				"'PYTHON_SINGLE_TARGET' is '${PYTHON_SINGLE_TARGET:-}'," \
				"'PYTHON_TARGETS' is '${PYTHON_TARGETS:-}'"
			if [ -z "${PYTHON_SINGLE_TARGET:-}" ]; then
				PYTHON_SINGLE_TARGET="${python_targets:+"${python_targets%%" "*}"}"
			fi
			if [ -z "${PYTHON_TARGETS:-}" ]; then
				PYTHON_TARGETS="${python_targets:-}"
			fi
			eval "$( # <- Syntax
					resolve_python_flags \
							"${USE:-}" \
							"${PYTHON_SINGLE_TARGET}" \
							"${PYTHON_TARGETS}"
				)"
			print "'python_targets' is '${python_targets:-}'," \
				"'PYTHON_SINGLE_TARGET' is '${PYTHON_SINGLE_TARGET:-}'," \
				"'PYTHON_TARGETS' is '${PYTHON_TARGETS:-}'"
		fi
		setenv USE "${USE}"
		setenv PYTHON_SINGLE_TARGET "${PYTHON_SINGLE_TARGET}"
		setenv PYTHON_TARGETS "${PYTHON_TARGETS}"

		if eval "$( # <- Syntax
				filter_toolchain_flags --env-only \
					-fgraphite -fgraphite-identity \
					-floop-nest-optimize -floop-parallelize-all
			)"
		then
			warn "Disabling graphite toolchain flags for stage3 build ..."
		fi
		if eval "$( filter_toolchain_flags --env-only -fopenmp )"; then
			warn "Disabling openmp toolchain flags for stage3 build ..."
		fi

		output
		output 'Resolved build variables for initial packages:'
		output '---------------------------------------------'
		output
		report_portage_environment ||
			die 'Unable to report Portage environment for initial packages'

		output
		output
		output ' * Building initial packages ...'
		output

		if ! echo "${USE:-${resolved_portage_use}}" |
				grep -Eq -- '(^|[^-])openmp'
		then
			warn "'openmp' USE flag is not set: app-crypt/libb2 may" \
				"encounter unresolvable dependency conflicts :("
		fi

		# We are hitting:
		#
		#  Error: changed section attributes for .eh_frame
		#
		# ... errors on amd64 (arm64 seems okay?) when attempting to (re)build
		# sys-libs/glibc - but only during this initial image-build: from a
		# 'gentoo-build' container the process succeeds reliably.  This  may be
		# due to USE flag or version mis-matches (possibly related to
		# USE='debuginfod', which seems to be causing issues right now?) or an
		# issue with the upstream stage3 image around commit 'eaffbac'?
		#
		if [ "${ARCH}" = 'amd64' ]; then
			[ -n "${_TARGET_CPU_CFLAGS:-}" ] ||
				die '_TARGET_CPU_CFLAGS is empty for the amd64 bootstrap toolchain build'
			if printf '%s' "${_TARGET_CPU_CFLAGS}" |
					LC_ALL='C' grep -q '[[:cntrl:]]'
			then
				die '_TARGET_CPU_CFLAGS contains a control character'
			fi
			(
				setenv CFLAGS \
					"${_TARGET_CPU_CFLAGS} -O2 -pipe -fno-asynchronous-unwind-tables"
				setenv CXXFLAGS \
					"${_TARGET_CPU_CFLAGS} -O2 -pipe"
				setenv CPPFLAGS ''
				setenv ROOT "${ROOT}"
				setenv SYSROOT="${ROOT}"
				setenv PORTAGE_CONFIGROOT="${SYSROOT}"
				invalidate_portage_env_cache

				do_emerge --build-defaults \
					sys-devel/binutils sys-devel/gcc sys-libs/glibc
			)
		fi

		for pkg in ${pkg_initial:-}; do
			for ROOT in $(
						echo "${extra_root:-}" "${ROOT}" |
							xargs -rn 1 |
							sort -u
					)
			do
				setenv ROOT "${ROOT}"
				setenv SYSROOT="${ROOT}"
				setenv PORTAGE_CONFIGROOT="${SYSROOT}"
				invalidate_portage_env_cache

				done_python_deps=0

				# There's no way to set per-package mutually-exclusive USE
				# flags without the use of external files with current versions
				# of portage :(
				#
				if [ -f "${SYSROOT}"/etc/portage/package.use ]; then
					printf >>"${SYSROOT}"/etc/portage/package.use \
						'\n%s hostname\n%s -hostname' \
							'sys-apps/net-tools' 'sys-apps/coreutils'
				else
					mkdir -p "${SYSROOT}"/etc/portage/package.use
					printf >"${SYSROOT}"/etc/portage/package.use/hostname \
						'\n%s hostname\n%s -hostname' \
							'sys-apps/net-tools' 'sys-apps/coreutils'
				fi

				# First package in '${pkg_initial}' to have python deps...
				#
				# TODO: It'd be nice to have a had_deps() function here to
				#       remove this hard-coding...
				#
				#       (There is 'equery depgraph', but it is unreliable with
				#       unlimited depth)
				#
				if [ $(( done_python_deps )) -eq 0 ] && {
						[ "${pkg}" = 'dev-lang/python' ] ||
						[ "${pkg}" = 'sys-apps/help2man' ]
					}
				then
					(
						done_python_deps=1

						setenv ROOT='/'
						setenv SYSROOT="${ROOT}"
						setenv PORTAGE_CONFIGROOT="${SYSROOT}"
						invalidate_portage_env_cache

						case "${ROOT:-}" in
							''|'/')
								pkgdir="$( LC_ALL='C' portageq pkgdir )"
								setenv PKGDIR="${PKGDIR:-"${pkgdir:-"/tmp"}"}/stages/stage3"
								unset pkgdir
								;;
							*)
								die "Unexpected value '${ROOT:-}' for ROOT" \
									"prior to buildling python prerequisites"
								;;
						esac

						# This first pass runs in the upstream stage3 root.
						# Retain every python target used by installed
						# interpreters while preparing prerequisites otherwise
						# Portage cannot replace a dependent set of Python
						# packages one target at a time.  The clean build root
						# below still uses only the targets requested for the
						# resulting image.
						installed_python_targets="$( # <- Syntax
								portageq match / dev-lang/python |
									sed -n \
										's|^dev-lang/python-\([0-9][0-9]*\)\.\([0-9][0-9]*\).*|python\1_\2|p' |
									sort -u |
									xargs
							)"
						profile_use_mask="${SYSROOT%/}/etc/portage/profile/use.mask"
						profile_use_mask_pp="${profile_use_mask}.python-prerequisites.${$}"

						# The following should be safe as the host file is a
						# bind-mount with a destination of
						# /etc/portage/.profile.override/use.mask
						cp -p -- "${profile_use_mask}" \
								"${profile_use_mask_pp}" ||
							die "Failed to backup '${profile_use_mask}' to" \
								"${profile_use_mask_pp}: ${?}"
						trap 'mv -f -- "${profile_use_mask_pp}" "${profile_use_mask}"' EXIT

						for installed_python_target in ${installed_python_targets}; do
							printf '\n-python_targets_%s\n' \
								"${installed_python_target}" >>"${profile_use_mask}"
						done

						eval "$( # <- Syntax
								resolve_python_flags \
									"${USE:-} ${use_essential} \
										${use_essential_gcc} python" \
									"${PYTHON_SINGLE_TARGET}" \
									"${PYTHON_TARGETS} ${installed_python_targets}"
							)"
						unset installed_python_target installed_python_targets
						PERL_FEATURES=''  # Negation ('-ithreads') not allowed
						USE="$( # <- Syntax
								echo " ${USE} " |
									sed 's/ perl_features_ithreads / /g' |
									sed 's/^ // ; s/ $//'
							)"

						# Requirement patched out for >=sys-devel/binutils-2.41
						#if [ "${ARCH}" = 'arm64' ]; then
						#	USE="gold ${USE:-}"
						#fi

						setenv USE "${USE}"
						setenv PERL_FEATURES "${PERL_FEATURES:-}"

						output
						output
						output 'Resolved build variables for python prerequisites:'
						output '-------------------------------------------------'
						output
						report_portage_environment ||
							die 'Unable to report Portage environment for python prerequisites'

						# Specifically python-3.12.6 is throwing:
						#
						#   ImportError: cannot import name 'HeaderWriteError'
						#   from 'email.errors'
						#
						# ... when built below, but only if PORTAGE_ELOG_SYSTEM
						# includes 'mail_summary' - without (or even with just
						# 'mail'), the process completes successfully as
						# expected.
						#
						PORTAGE_ELOG_SYSTEM='echo save'
						export PORTAGE_ELOG_SYSTEM

						# ROOT == '/'
						output
						output
						output " * Building python prerequisites into ROOT" \
							"'${ROOT:-"/"}' ..."
						#
						# Include sys-devel/gcc and dev-libs/isl here in case
						# graphite USE flags are enabled...
						#
						# Update: Despite valid binary packages existing,
						#         portage is now insisting on rebuilding
						#         app-crypt/libb2, which then fails because gcc
						#         reports that libisl isn't present and so
						#         graphie flags are invalid.  Except that
						#         portage thinks that it is present in both
						#         roots, and the USE flags match the CFLAGS
						#         requirements.  This makes no sense :(
						#
						# This process now seems to be pulling-in
						# dev-libs/libxml2[-python] which has flag-conflicts
						# with dev-libs/libxslt which requires
						# dev-libs/libxml2[python] - let's see whether adding
						# both resolves this issue...
						#
						# Permit scheduled rebuilds to replace installed
						# instances where the dev-lang/python USE flags no
						# longer match.  The installed targets retained above
						# allow Portage to update this set directly, where
						# '--emptytree' would unnecessarily rebuild the
						# stage3's complete set of dependencies before the
						# clean ROOT is populated below.
						do_emerge --build-defaults --update --newuse \
							app-crypt/libb2 \
							app-crypt/libmd \
							dev-libs/isl \
							dev-libs/libbsd \
							dev-libs/libxml2 \
							dev-libs/libxslt \
							dev-python/hatchling \
							dev-python/setuptools \
							sys-devel/gcc # || :

						mv -f -- "${profile_use_mask_pp}" \
								"${profile_use_mask}" ||
							die "Failed to restore '${profile_use_mask_pp}'" \
								"to ${profile_use_mask_pp}: ${?}"
						trap - EXIT

						unset profile_use_mask profile_use_mask_pp

						validate_python_installation "python pre-requisites"
					)

					# Install same dependencies again within our build ROOT...
					#
					(
						setenv SYSROOT="/"
						setenv PORTAGE_CONFIGROOT="${SYSROOT}"
						invalidate_portage_env_cache

						case "${ROOT:-}" in
							''|'/')
								die "Unexpected value '${ROOT:-}' for ROOT" \
									"prior to buildling python prerequisites"
								;;
							*)
								:
								;;
						esac

						eval "$( # <- Syntax
								resolve_python_flags \
										"${USE:-} ${use_essential} \
											${use_essential_gcc}" \
										"${PYTHON_SINGLE_TARGET}" \
										"${PYTHON_TARGETS}"
							)"
						PERL_FEATURES=''  # Negation ('-ithreads') not allowed
						USE="$( # <- Syntax
								# Remove certain USE flags to prevent
								# unnecessary rebuilds...
								echo " ${USE} " |
									sed 's/ perl_features_ithreads / /g' |
									sed 's/^ // ; s/ $//'
							)"

						# Requirement patched out for >=sys-devel/binutils-2.41
						#if [ "${ARCH}" = 'arm64' ]; then
						#	USE="gold ${USE:-}"
						#fi
						setenv USE "${USE}"
						setenv PERL_FEATURES "${PERL_FEATURES:-}"

						# ROOT == '/build'
						output
						output
						output " * Building python prerequisites into ROOT" \
							"'${ROOT}' ..."

						# Include sys-devel/gcc and dev-libs/isl here in case
						# graphite USE flags are enabled...
						#
						# Additionally, (at least) app-arch/libarchive,
						# app-crypt/libb2, sys-devel/gettext and
						# sys-libs/libxcrypt depend on 'libgomp', but aren't
						# rebuilt when 'openmp' is removed from sys-devel/gcc.
						#
						# With '--emptytree', portage is trying to install
						# sys-devel/gcc to "${ROOT}" with the appropriate
						# flags, but first to re-merge it into '/' with empty
						# flags, which then breaks later builds with graphite
						# CFLAGS :(
						#
						# N.B. Even if sys-devel/gcc is built with
						#      USE='graphite' in a ROOT other than '/', the
						#      compiler used to build further packages will
						#      still be the ROOT='/' one!
						#
						(
							eval "$( # <- Syntax
									filter_toolchain_flags --env-only \
										-fgraphite \
										-fgraphite-identity \
										-floop-nest-optimize \
										-floop-parallelize-all \
										-fopenmp
								)" || :
							do_emerge --build-defaults \
								dev-libs/isl \
								sys-devel/gcc
						)

						do_emerge --build-defaults \
							app-arch/libarchive \
							app-crypt/libb2 \
							app-crypt/libmd \
							dev-libs/libbsd \
							dev-python/hatchling \
							dev-python/setuptools \
							sys-devel/gettext \
							sys-libs/libxcrypt # || :

						validate_python_installation "python pre-requisites"
					)
				elif [ "${pkg}" = 'dev-perl/Locale-gettext' ]; then  # [ "${pkg}" != 'sys-apps/help2man' ]
					(
						case "${ROOT:-}" in
							''|'/')
								die "Unexpected value '${ROOT:-}' for ROOT" \
									"prior to buildling perl prerequisites"
								;;
							*)
								:
								;;
						esac

						output
						output
						output " * Building perl (without ithreads) into ROOT" \
							"'${ROOT:-"/"}' for package '${pkg}' ..."

						# Using --emptytree below causes portage to
						# unnecessarily rebuild existing root-dependencies
						# without any USE flags set, breaking the process if
						# graphite-specific CFLAGS are active.  So far we've
						# been trying to ensure that the correct USE flags are
						# present to suit the user's CFLAGS, but instead if
						# the approach below doesn't work and --emptytree is
						# needed (which is due to portage limitations in the
						# first place), then we'll have to filter the user's
						# CFLAGS simply in order to proceed >:(
						#
						# shellcheck disable=SC2046,SC2086
							PERL_FEATURES='' \
							USE="$( # <- Syntax
									echo " ${USE} ${use_essential}" \
											"${use_essential_gcc}" \
											"-perl_features_ithreads " |
										sed 's/ perl_features_ithreads / /g' |
										xargs -rn 1 |
										sort |
										uniq |
										xargs -r
								)" \
						do_emerge \
								--build-defaults \
							dev-lang/perl $(
									grep -lw 'perl_features_ithreads' \
											"${ROOT:-}"/var/db/pkg/*/*/IUSE |
										rev |
										cut -d'/' -f 2-3 |
										rev |
										sed 's/^/>=/' |
										xargs -r
								) \
							"${pkg}" # || :
								#--emptytree \
					)
				elif [ "${pkg}" = 'sys-apps/util-linux' ]; then  # [ "${pkg}" != 'dev-perl/Locale-gettext' ] && [ "${pkg}" != 'sys-apps/help2man' ]

					# It's unclear whether we hit a one-time problem with a bad
					# package or a new build issue, but we had a circular
					# dependency when building sys-apps/util-linux of
					# libidn2 -> libunistring -> glibc -> libidn2
					output
					output
					output " * Building initial package '${pkg:-}' into ROOT" \
						"'${ROOT:-"/"}'" \
						"${pkg_exclude:+"excluding packages with '${pkg_exclude}' "}..."

					case "${ROOT:-}" in
						''|'/')
							die "Unexpected value '${ROOT:-}' for ROOT" \
								"prior to buildling initial package '${pkg:-}'"
							;;
						*)
							:
							;;
					esac

					# shellcheck disable=SC2086
					if ! do_emerge --initial-defaults "${pkg}" ${pkg_exclude:-}
					then
						pkg_dep=''
						for pkg_dep in sys-libs/glibc dev-libs/libunistring \
								net-dns/libidn2
						do
							output
							output
							output " * Building dependencies for initial" \
								"package '${pkg_dep:-}' for ROOT '${ROOT:-"/"}'"

							# shellcheck disable=SC2086
							do_emerge --initial-defaults --onlydeps \
								--with-bdeps=y "${pkg_dep}"

							output
							output
							output " * Rebuilding initial package" \
								"'${pkg_dep:-}' without merging for ROOT" \
								"'${ROOT:-"/"}'"

							do_emerge --initial-defaults --buildpkgonly \
								"${pkg_dep}"
						done
						unset pkg_dep

						output
						output
						output " * Building initial package '${pkg:-}' into" \
							"ROOT '${ROOT:-"/"}'" \
							"${pkg_exclude:+"excluding packages with '${pkg_exclude}' "}..."
						do_emerge --initial-defaults "${pkg}" ${pkg_exclude:-}
					fi
				else  # [ "${pkg}" != 'sys-libs/glibc' ] && [ "${pkg}" != 'dev-perl/Locale-gettext' ] && [ "${pkg}" != 'sys-apps/help2man' ]

					output
					output
					output " * Building initial package '${pkg:-}' into ROOT" \
						"'${ROOT:-"/"}'" \
						"${pkg_exclude:+"excluding packages with '${pkg_exclude}' "}..."

					case "${ROOT:-}" in
						''|'/')
							die "Unexpected value '${ROOT:-}' for ROOT" \
								"prior to buildling initial package '${pkg:-}'"
							;;
						*)
							:
							;;
					esac

					# shellcheck disable=SC2086
					do_emerge --initial-defaults "${pkg}" ${pkg_exclude:-} # || :
				fi  # [ "${pkg}" = 'sys-apps/help2man' ]

				# For some reason, after dealing with /usr/sbin being a symlink
				# to /usr/bin, the resultant /usr/sbin/etc-update isn't found
				# when this following line is encountered, despite both
				# elements still appearing in $PATH...
				LC_ALL='C' /usr/sbin/etc-update --quiet --preen
				find "${ROOT}"/etc/ \
					-type f \
					-regex '.*\._\(cfg\|mrg\)[0-9]+_.*' \
					-delete

				if echo " ${pkg} " | grep -q -- ' app-shells/bash '; then
					fix_sh_symlink "${ROOT}" 'pre-deploy'
				fi

				if [ -f "${SYSROOT}"/etc/portage/package.use ]; then
					sed -e '/hostname$/ d' \
						-i "${SYSROOT}"/etc/portage/package.use
				else
					[ -e "${SYSROOT}"/etc/portage/package.use/hostname ] &&
						rm "${SYSROOT}"/etc/portage/package.use/hostname
				fi
			done  # for ROOT in $(...)
		done  # for pkg in ${pkg_initial:-}
		unset pkg
	)
fi  # [ -n "${pkg_initial:-}" ]

output
output
output ' * Building @system packages ...'

(
	#set -x

	# sys-apps/shadow is needed for /sbin/nologin;
	#
	# dev-libs/icu is needed for circular dependencies on icu -> python -> ...
	#	sqlite -> icu;
	#
	# libarchive is a frequent dependency, and so quicker to pull-in here
	#
	pkg_system="@system sys-devel/gcc sys-apps/shadow dev-libs/icu app-arch/libarchive ${pkg_initial:-} ${pkg_exclude:-}"

	USE="${USE:+"${USE} "}${use_essential_gcc}"
	# Update: 'nptl' USE flag now seems to have been removed from current
	# ebuilds, but this can't do much harm...
	if
		  echo " ${USE} " | grep -q -- ' -nptl ' ||
		! echo " ${USE} " | grep -q -- ' nptl '
	then
		print "USE flag 'nptl' missing from or disabled in \$USE"
		USE="nptl${USE:+" $( echo "${USE}" | sed 's/ \?-\?nptl \?/ /' ) "}"
		print "USE is now '${USE}'"
	fi
	setenv USE "${USE}"

	if eval "$( # <- Syntax
			filter_toolchain_flags --env-only \
				-fgraphite -fgraphite-identity \
				-floop-nest-optimize -floop-parallelize-all
		)"
	then
		warn "Disabling graphite toolchain flags for system build ..."
	fi
	if eval "$( filter_toolchain_flags --env-only -fopenmp )"; then
		warn "Disabling openmp toolchain flags for system build ..."
	fi

	for ROOT in $(
				echo '/' "${extra_root:-}" "${ROOT}" |
					xargs -rn 1 |
					sort -u
			)
	do
		setenv ROOT "${ROOT}"
		setenv SYSROOT="${ROOT}"
		setenv PORTAGE_CONFIGROOT="${SYSROOT}"
		invalidate_portage_env_cache

		case "${ROOT:-}" in
			''|'/')
				pkgdir="$( LC_ALL='C' portageq pkgdir )"
				setenv PKGDIR="${PKGDIR:-"${pkgdir:-"/tmp"}"}/stages/system"
				unset pkgdir
				;;
			*)
				:
				;;
		esac

		output
		output
		output "Resolved build variables for @system in ROOT '${ROOT}':"
		output '------------------------------------'
		output
		report_portage_environment ||
			die "Unable to report Portage environment for @system in ROOT '${ROOT}'"

		output
		output
		output " * Ensuring we have sys-apps/baselayout ..."
		[ ! -f "${ROOT%"/"}/var/lock" ] || rm "${ROOT%"/"}/var/lock"
		#	debug=1 \
		do_emerge --system-defaults sys-apps/baselayout

		# portage is tripping over sys-devel/gcc[openmp] :(
		#
		output
		output
		output " * Ensuring we have sys-devel/gcc ..."
		#	debug=1 \
			USE="openmp${USE:+" ${USE} "}" \
		do_emerge --system-defaults sys-devel/gcc

		#	debug=1 \
			USE="openmp${USE:+" ${USE} "}" \
		do_emerge --system-defaults app-arch/libarchive \
			app-crypt/libb2 sys-devel/gettext sys-libs/libxcrypt

		# ... likewise sys-apps/net-tools[hostname] (for which the recommended
		# fix is sys-apps/coreutils[hostname]?)
		#
		output
		output
		output " * Ensuring we have sys-apps/coreutils ..."
		#	debug=1 \
			USE="${USE:+"${USE} "}-hostname" \
		do_emerge --system-defaults sys-apps/coreutils

		output
		output
		output " * Ensuring we have sys-apps/net-tools ..."
		#	debug=1 \
			USE="hostname${USE:+" ${USE}"}" \
		do_emerge --system-defaults sys-apps/net-tools

		# Try to prevent preserved rebuilds being required...
		#
		# -gmp blocks gnutls...
		#
		output
		output
		output " * Trying to avoid preserved libraries ..."
		# An older Python slot can remain installed in the stage3 while the
		# requested slot is rebuilt.  Such an interpreter may still require
		# sys-libs/gdbm[berkdb], even though the requested interpreter below is
		# deliberately rebuilt with USE=-gdbm.  Preserve that dependency until
		# the old Python targets are removed later in the build.
		python_dependency_use=''
		if grep -Eq '(^| )gdbm( |$)' \
				"${ROOT%"/"}"/var/db/pkg/dev-lang/python-*/USE 2>/dev/null
		then
			python_dependency_use='berkdb'
		fi
		# shellcheck disable=SC2046,SC2086
		#	debug=1 \
			USE="asm${python_dependency_use:+" ${python_dependency_use}"} cxx gmp minimal openssl perl_features_ithreads${USE:+" ${USE}"} -ensurepip -gdbm -ncurses -readline -sqlite -zstd" \
			PERL_FEATURES="ithreads" \
		do_emerge --once-defaults $(
				grep -lw 'perl_features_ithreads' \
						"${ROOT:-}"/var/db/pkg/*/*/IUSE |
					rev |
					cut -d'/' -f 2-3 |
					rev |
					sed 's/^/>=/' |
					xargs -r
			) \
			net-libs/gnutls \
			dev-libs/nettle \
			dev-lang/python \
			dev-lang/perl \
			sys-libs/gdbm
		unset python_dependency_use

		validate_python_installation "preserved-library avoidance"

		root_use='' arm64_use=''
		if [ -z "${ROOT:-}" ] || [ "${ROOT}" = '/' ]; then
			root_use='-acl compat -bzip2 -e2fsprogs -expat -iconv -lzma -lzo -nettle -xattr -zstd'
		fi
		# These packages seem to include sys-process/procps, which is breaking
		# due to (forced) USE='unicode' requiring USE='ncurses'...
		#
		[ "${ARCH:-}" = 'arm64' ] && arm64_use='ncurses'

		output
		output
		output " * Ensuring we have system packages ..."
		# For some reason, portage is selecting dropbear to satisfy
		# virtual/ssh?
		#
		# We get lots of:
		#
		#  * FEATURES=dedupdebug is enabled but the dwz binary could not be
		#  * found. This feature will not work unless dwz is installed!
		#
		# ... here if this FEATURE isn't disabled.
		#
		# FIXME: Forcing 'openmp'?
		#

		# sys-devel/dwz relies on a configured sys-devel/binutils-config
		# already being present...
		#
			FEATURES='-dedupdebug' \
			USE="${arm64_use:+"${arm64_use} "}${root_use:+"${root_use} "}${USE:-}" \
		do_emerge \
				--system-defaults \
			sys-devel/binutils sys-devel/binutils-config
		# --system-defaults is intentionally not oneshot and can restore a stale
		# stage3 slot pin, so normalise selection after this rebuild as well.
		select_latest_binutils ||
			die "Unable to select @system binutils in ROOT '${ROOT:-"/"}'"
		# shellcheck disable=SC1091
		. "${SYSROOT%"/"}/etc/profile"

		# shellcheck disable=SC2086
		#	debug=1 \
			FEATURES='-dedupdebug' \
			USE="cxx gmp openmp openssl${arm64_use:+" ${arm64_use}"}${root_use:+" ${root_use}"}${USE:+" ${USE}"} -extra-filters -nettle -nls" \
		do_emerge \
				--exclude='dev-libs/libtomcrypt' \
				--exclude='net-misc/dropbear' \
				--exclude='sys-apps/net-tools' \
				--system-defaults \
			${pkg_system} dev-libs/nettle net-libs/gnutls dev-lang/python \
				dev-libs/libxml2 sys-devel/gettext \
				app-arch/libarchive app-crypt/libb2 sys-devel/dwz \
				sys-devel/gettext sys-libs/libxcrypt
		unset root_use

		validate_python_installation "system packages"

		output
		output
		output " * Rebuilding any preserved dependencies ..."
		# We're hitting errors here that dev-libs/nettle[gmp] is required...
		#	debug=1 \
			USE="asm openssl${USE:+" ${USE}"}-ensurepip -gdbm -ncurses -readline -sqlite -zstd" \
		do_emerge --preserved-defaults '@preserved-rebuild'

		validate_python_installation "preserved dependencies"
	done  # for ROOT in $(...)
)  # @system

# For some reason, after dealing with /usr/sbin being a symlink to /usr/bin,
# the resultant /usr/sbin/etc-update isn't found when this following line is
# encountered, despite both elements still appearing in $PATH...
LC_ALL='C' /usr/sbin/etc-update --quiet --preen
find "${ROOT}"/etc/ -type f -regex '.*\._\(cfg\|mrg\)[0-9]+_.*' -delete

# Ensure we have a valid /bin/sh symlink in our ROOT...
#
fix_sh_symlink "${ROOT}" '@system'

# ... and fix the default bash prompt setup w.r.t. 'screen' window names!
#
# N.B. Compatibility-only: actual configuration is now in /etc/bash/bashrc.d/
#
if [ -s /etc/bash/bashrc.patch ]; then
	if [ -s "${ROOT}"/etc/bash/bashrc ]; then
		if grep -q -- 'PS1=' "${ROOT}"/etc/bash/bashrc; then
			if ! command -v patch >/dev/null 2>&1; then
				warn "@system build has not installed package" \
					"'sys-devel/patch'"
			else
				#pushd >/dev/null "${ROOT}"/etc/bash/  # bash only
				src_cwd="${PWD}"
				cd "${ROOT}"/etc/bash/ ||
					die "chdir() to '${ROOT%"/"}/etc/bash' failed: ${?}"

				output ' * Patching /etc/bash/bashrc ...'
				patch -p1 -r - -s </etc/bash/bashrc.patch ||
					die "Applying patch to bashrc failed: ${?}"

				#popd >/dev/null  # bash only
				cd "${src_cwd}" ||
					die "chdir() to '${src_cwd}' failed: ${?}"
				unset src_cwd
			fi
		fi
	else
		warn "'${ROOT%"/"}/etc/bash/bashrc' does not exist or is empty"
	fi

	rm /etc/bash/bashrc.patch
fi

output
output
output ' * Cleaning up ...'

# Save failed build logs...
# (e.g. /var/tmp/portage/app-misc/mime-types-9/temp/build.log)
#
# shellcheck disable=SC2012
if [ -n "$( # <- Syntax
			ls -1 "${PORTAGE_TMPDIR}"/portage/*/*/temp/build.log 2>/dev/null |
				head -n 1
		)" ]
then
	mkdir -p "${PORTAGE_LOGDIR}"/failed
	file='' cat='' pkg=''
	for file in "${PORTAGE_TMPDIR}"/portage/*/*/temp/build.log; do
		cat="$( echo "${file}" | rev | cut -d'/' -f 4 | rev )"
		pkg="$( echo "${file}" | rev | cut -d'/' -f 3 | rev )"
		mkdir -p "${PORTAGE_LOGDIR}/failed/${cat}"
		mv "${file}" "${PORTAGE_LOGDIR}/failed/${cat}/${pkg}.log"
	done
	unset pkg cat file
fi

# Cleanup any failed bulids/temporary files...
#
[ ! -f "${ROOT}"/etc/portage/profile/package.provided ] ||
	rm "${ROOT}"/etc/portage/profile/package.provided
[ ! -f "${ROOT}"/etc/portage/profile/packages ] ||
	rm "${ROOT}"/etc/portage/profile/packages
[ ! -e "${ROOT}"/usr/src/linux ] ||
	rm -r "${ROOT}"/usr/src/linux*
[ ! -d "${ROOT}/${PORTAGE_TMPDIR}/portage" ] ||
	rm -r "${ROOT}/${PORTAGE_TMPDIR}/portage"
[ ! -d "${PORTAGE_TMPDIR}/portage" ] ||
	rm -r "${PORTAGE_TMPDIR}/portage"

output
output ' * System deployment complete'

# Check for ROOT news...
#if LC_ALL='C' eselect --colour=yes news read new |
#		grep -Fv -- 'No news is good news.'
#then
#	printf '\n---\n\n'
#fi

# At this point, we should have a fully-built @system!

export EMERGE_DEFAULT_OPTS="${EMERGE_DEFAULT_OPTS:+"${EMERGE_DEFAULT_OPTS} "} --with-bdeps=y --with-bdeps-auto=y"
invalidate_portage_env_cache

output
output
output 'Resolved build variables after init stage:'
output '-----------------------------------------'
output
report_portage_environment ||
	die 'Unable to report Portage environment after init stage'

export PATH="${path}"
unset path

unset QA_XLINK_ALLOWED
setenv FEATURES="$( # <- Syntax
		filter_features_flags 'clean' 'fail-clean'
	) -clean -fail-clean"

# Save environment for later docker stages...
restore_pkgdir_seed_environment
printf "#FILTER: '%s'\n\n" \
	"${environment_filter}" > "${ROOT}${environment_file}"
export -p |
		grep -E -- '^(declare -x|export) .*=' |
		grep -Ev -- "${environment_filter}" | \
		sed -r 's/\s+/ /g ; s/^(export [a-z][a-z0-9_]+=")\s+/\1/i' | \
		grep -v \
				-e '^export [a-z_]' \
				-e '=""$' \
	>> "${ROOT}${environment_file}" || :
test -e "${ROOT}${environment_file}" ||
	warn "'${ROOT%"/"}${environment_file}' does not exist"
test -s "${ROOT}${environment_file}" ||
	warn "'${ROOT%"/"}${environment_file}' is empty"
grep -- ' ROOT=' "${ROOT}${environment_file}" &&
	die "Invalid 'ROOT' directive in '${ROOT%"/"}${environment_file}'"
configure_pkgdir_seed
#output ' * Initial propagated environment:\n\n%s\n\n' "$( # <- Syntax
#		cat "${ROOT}${environment_file}"
#	)"

case "${1:-}" in
	'')
		output
		output
		output " * Building default '${package}' package ..."

		(
			for ROOT in $(
						echo "${extra_root:-}" "${ROOT}" |
							xargs -rn 1 |
							sort -u
					)
			do
				setenv ROOT "${ROOT}"
				setenv SYSROOT="${ROOT}"
				setenv PORTAGE_CONFIGROOT="${SYSROOT}"
				invalidate_portage_env_cache

				do_emerge --once-defaults "${package}" || rc=${?}
				if [ $(( rc )) -ne 0 ]; then
					error "Default package build for root '${ROOT}': ${rc}"
					break
				fi
			done
			exit ${rc}  # from subshell
		) || rc=${?}

		check ${rc} "${package}"

		exit ${rc}
		;;

	sh|/bin/sh)
		[ -n "${2:-}" ] && shift

		exec /bin/sh "${@}"
		;;

	bash|/bin/bash)
		[ -n "${2:-}" ] && shift

		exec /bin/bash "${@}"
		;;

	*)
		output
		output
		output " * Building requested '$( # <- Syntax
				printf '%s' "${*}" |
					sed 's/--[^ ]\+ \?//g'
			)' packages ${post_pkgs:+"(with post-package list) "}..."

		(
			for ROOT in $(
						echo "${extra_root:-}" "${ROOT}" |
							xargs -rn 1 |
							sort -u
					)
			do
				setenv ROOT "${ROOT}"
				setenv SYSROOT="${ROOT}"
				setenv PORTAGE_CONFIGROOT="${SYSROOT}"
				invalidate_portage_env_cache

				# shellcheck disable=SC2086
				do_emerge --multi-defaults "${@}" || rc=${?}
				if [ $(( rc )) -ne 0 ]; then
					error "Package build for root '${ROOT}': ${rc}"
					break
				fi
			done
			exit ${rc}  # from subshell
		) || rc=${?}

		check ${rc} "${@}"

		if [ -z "${post_pkgs:-}" ]; then
			exit ${rc}
		fi


		output
		output
		output " * Building specified post-installation '${post_pkgs}'" \
			"packages ${post_use:+"with USE='${post_use}' "}..."

		[ -n "${post_use:-}" ] && setenv USE="${post_use}"
		eval "$( # <- Syntax
				resolve_python_flags \
					"${USE:-}" \
					"${PYTHON_SINGLE_TARGET:-}" \
					"${PYTHON_TARGETS:-}"
			)"

		output
		output
		output 'Resolved build variables for post-installation packages:'
		output '-------------------------------------------------------'
		output
		report_portage_environment ||
			die 'Unable to report Portage environment for post-installation packages'

		if [ -n "${EMERGE_OPTS:-}" ] &&
			echo " ${EMERGE_OPTS} " | grep -Eq -- ' --single(-post)? '
		then
			flags=''
			for arg in "${@}" ${post_pkgs}; do
				case "${arg}" in
					-*)
						flags="${flags:+"${flags} "}${arg}"
						;;
				esac
			done
			for arg in ${post_pkgs}; do
				case "${arg}" in
					-*)	continue ;;
					*)
						output
						output
						output " * Building single post-package '${arg}'" \
							"from '${post_pkgs}' ..."
						(
							for ROOT in $(
										echo "${extra_root:-}" "${ROOT}" |
											xargs -rn 1 |
											sort -u
									)
							do
								setenv ROOT "${ROOT}"
								setenv SYSROOT="${ROOT}"
								setenv PORTAGE_CONFIGROOT="${SYSROOT}"
								invalidate_portage_env_cache

								# shellcheck disable=SC2086
								do_emerge --defaults ${parallel} \
									--usepkg=y ${flags:-} ${arg} || rc=${?}

								if [ $(( rc )) -ne 0 ]; then
									error "Single post-package build" \
										"for root '${ROOT}': ${rc}"
									break
								fi
							done
							exit ${rc}  # from subshell
						) || rc=${?}
						;;
				esac
			done  # for arg in ${post_pkgs}

		else  # ! grep -Eq -- ' --single(-post)? ' <<<" ${EMERGE_OPTS} "
			(
				for ROOT in $(
							echo "${extra_root:-}" "${ROOT}" |
								xargs -rn 1 |
								sort -u
						)
				do
					setenv ROOT "${ROOT}"
					setenv SYSROOT="${ROOT}"
					setenv PORTAGE_CONFIGROOT="${SYSROOT}"
					invalidate_portage_env_cache

					output
					output
					output " * Building temporary post-packages" \
						"'app-crypt/libb2 sys-apps/coreutils sys-devel/gcc" \
						"sys-devel/gettext sys-libs/glibc' to ROOT" \
						"'${ROOT:-"/"}' ..."

					# If we don't include 'openmp' in the USE flags here, we
					# hit a hard dependencies failure when performing the
					# ROOT='/build' Stage 1b cleanup below :(
					#
					# shellcheck disable=SC2086
					#	USE="compile-locales minimal multiarch ${use_essential_gcc} -gmp -openmp" \
					# shellcheck disable=SC2086
						USE="compile-locales minimal multiarch openmp ${use_essential_gcc} -gmp" \
					do_emerge --defaults ${parallel} --usepkg=y \
							app-arch/libarchive \
							app-crypt/libb2 \
							sys-apps/coreutils \
							sys-devel/gcc \
							sys-devel/gettext \
							sys-libs/glibc \
							sys-libs/libxcrypt ||
						rc=${?}
					if [ $(( rc )) -ne 0 ]; then
						error "Temporary post-packages build for root" \
							"'${ROOT}': ${rc}"
						break
					fi

					output
					output
					output " * Building post-packages '${post_pkgs}' to ROOT '${ROOT:-"/"}' ..."

					# shellcheck disable=SC2086
						USE='asm compile-locales gmp minimal multiarch native-extensions ssl ssp xattr' \
					do_emerge --defaults ${parallel} --usepkg=y \
						${post_pkgs} || rc=${?}

					if [ $(( rc )) -ne 0 ]; then
						error "Post-packages build for root '${ROOT}': ${rc}"
						break
					fi
				done
				exit ${rc}  # from subshell
			) || rc=${?}
		fi

		check ${rc} "${@}"

		# Attempt to clean-up Python packages/versions...
		#

		if [ -z "${stage3_flags:-}" ]; then
			die "No cached stage3 data - cannot clean-up Python packages"
		fi

		BUILD_USE="${USE:-}"
		BUILD_PYTHON_SINGLE_TARGET="${python_targets:+"${python_targets%%" "*}"}"
		BUILD_PYTHON_TARGETS="${python_targets:-}"
		eval "$( # <- Syntax
				resolve_python_flags \
						"${BUILD_USE}" \
						"${BUILD_PYTHON_SINGLE_TARGET}" \
						"${BUILD_PYTHON_TARGETS}" |
					sed 's/^setenv /BUILD_/'
			)"
		export BUILD_USE BUILD_PYTHON_SINGLE_TARGET BUILD_PYTHON_TARGETS

		ROOT_USE="${USE:+"${USE} "}$( get_stage3 --values-only USE )"
		ROOT_PYTHON_SINGLE_TARGET="${PYTHON_SINGLE_TARGET:+"${PYTHON_SINGLE_TARGET} "}$( # <- Syntax
				get_stage3 --values-only PYTHON_SINGLE_TARGET
			)"
		ROOT_PYTHON_TARGETS="${PYTHON_TARGETS:+"${PYTHON_TARGETS} "}$( #
				get_stage3 --values-only PYTHON_TARGETS
			)"
		eval "$( # <- Syntax
				resolve_python_flags \
						"${ROOT_USE}" \
						"${ROOT_PYTHON_SINGLE_TARGET}" \
						"${ROOT_PYTHON_TARGETS}" |
					sed 's/^setenv /ROOT_/'
			)"
		# FIXME: ROOT_PYTHON_SINGLE_TARGET, ROOT_PYTHON_TARGETS unused
		export ROOT_USE ROOT_PYTHON_SINGLE_TARGET ROOT_PYTHON_TARGETS

		print "Checking for multiple 'python_target'(s) in USE" \
			"('${ROOT_USE}') ..."
		if [ $(( $(
					echo "${ROOT_USE}" |
						xargs -rn 1 |
						grep -c \
							-e '^python_single_target_' \
							-e '^python_targets_'
				) )) -gt 2 ]
		then
			targets='' remove='' arg=''

			targets="$( # <- Syntax
					echo "${ROOT_USE}" |
						xargs -rn 1 |
						grep -- '^python_targets_python' |
						sed 's/python_targets_//' |
						xargs -r
				)"
			print "Current python_targets: '${targets}'"
			[ -n "${BUILD_PYTHON_TARGETS:-}" ] ||
				BUILD_PYTHON_TARGETS="${BUILD_PYTHON_SINGLE_TARGET:-"${targets}"}"

			remove="$( # <- Syntax
					for arg in ${targets}; do
						if ! echo " ${BUILD_PYTHON_TARGETS} " |
								grep -qw -- "${arg}"
						then
							echo "${arg}"
						fi
					done |
						xargs -r
				)"
			print "python_targets to remove: '${remove}'"

			if [ -n "${remove:-}" ]; then
				output
				output
				output " * Cleaning old python targets '${remove}' ..."
				(
					arg='' use='' pkgs='' remove_pkgs=''

					# Add prefix to each item in ${remove}...
					for arg in ${remove}; do
						use="${use:+"${use} "}python_targets_${arg}"
					done
					remove="${use}" use=''

					# loop to allow 'break'...
					# shellcheck disable=SC2066
					for ROOT in $(
								echo '/' "${ROOT}" |
									xargs -rn 1 |
									sort -u |
									xargs -r
							)
					do
						pkgs=''
						setenv ROOT "${ROOT}"
						setenv SYSROOT="${ROOT}"
						setenv PORTAGE_CONFIGROOT="${SYSROOT}"
						invalidate_portage_env_cache

						setenv PYTHON_SINGLE_TARGET="${BUILD_PYTHON_SINGLE_TARGET}"
						if [ "${ROOT}" = '/' ]; then
							USE="$( get_stage3 --values-only USE )"
							setenv PYTHON_TARGETS="$( # <- Syntax
									get_stage3 --values-only PYTHON_TARGETS
								)"
							eval "$( # <- Syntax
									resolve_python_flags \
										"${USE}" \
										"${PYTHON_SINGLE_TARGET}" \
										"${PYTHON_TARGETS}"
								)"
						else
							USE="${BUILD_USE}"
							setenv PYTHON_TARGETS="${BUILD_PYTHON_TARGETS}"
							eval "$( # <- Syntax
									resolve_python_flags \
										"${USE}" \
										"${PYTHON_SINGLE_TARGET}" \
										"${PYTHON_TARGETS}"
								)"
						fi
						USE="${USE}$( # <- Syntax
								flag=''
								if [ -n "${use_essential:-}" ]; then
									for flag in ${os_headers_arch_flags}; do
										if echo " ${use_essential} " |
												grep -qw -- "${flag}"
										then
											printf ' %s' "${flag}"
										fi
									done
								fi
							)"

						use=''
						for arg in ${USE}; do
							print "Checking for '${arg}' in '${remove}' ..."

							if echo "${remove}" | grep -qw -- "${arg}"; then
								use="${use:+"${use} "}-${arg}"
								print " .. matched - 'use' is now '${use}'"
									pkgs="${pkgs:-} $( # <- Syntax
											find "${ROOT%"/"}/var/db/pkg/" \
													-mindepth 3 \
													-maxdepth 3 \
													-type f \
													-name 'USE' \
													-print0 |
												xargs -r0 grep -Flw -- "${arg}" |
												sed 's|^.*/var/db/pkg/|>=| ; s|/USE$||' |
												xargs -r
										)"
								pkgs="$(
										echo "${pkgs}" |
											xargs -rn 1 |
											sort -V |
											uniq
									)"
								print "'pkgs' is now '${pkgs}'"
							else
								print "No match"

								case "${arg}" in
									python_single_target_*)
										continue
										;;
								esac
								use="${use:+"${use} "}${arg}"
								print "Added term - 'use' is now '${use}'"
							fi
						done  # arg in ${USE}
						print "use: '${use}'"

						USE="$( # <- Syntax
								echo "${use:-} python_single_target_${PYTHON_SINGLE_TARGET}" |
									xargs -rn 1 |
									sort |
									uniq |
									xargs -r
							)"
						eval "$( # <- Syntax
								resolve_python_flags \
									"${USE}" \
									"${PYTHON_SINGLE_TARGET}" \
									"${PYTHON_TARGETS}"
							)"
						setenv USE "${USE}"
						if [ -z "${pkgs:-}" ]; then
							print "No packages in root '${ROOT}' were built" \
								"with old python targets '${remove}', skipping"
							continue
						fi


						pkgs="${pkgs:-} $( # <- Syntax
								find "${ROOT%"/"}/var/db/pkg/dev-python/" \
										-mindepth 1 \
										-maxdepth 1 \
										-type d \
										-print |
									sed 's|^.*/var/db/pkg/|>=| ; s|/$||'
							)"

						output
						output
						output "Resolved build variables for python cleanup stage 1 in ROOT '${ROOT}':"
						output '---------------------------------------------------'
						output
						(
							export SYSROOT="${ROOT}" PORTAGE_CONFIGROOT="${ROOT}"
							invalidate_portage_env_cache
							report_portage_environment
						) || die 'Unable to report Portage environment for python cleanup stage 1'
						print "pkgs: '${pkgs}'"
						# shellcheck disable=SC2086
						partition_python_rebuild_packages \
							"${PYTHON_SINGLE_TARGET}" ${pkgs} || {
							error "Unable to classify packages for the Python cleanup"
							rc=1
							break
						}
						pkgs="${python_rebuild_packages}"
						if [ -n "${python_obsolete_packages:-}" ]; then
							output "Obsolete packages with no supported destination" \
								"Python target: '${python_obsolete_packages}'"
						fi

						# shellcheck disable=SC2015,SC2046,SC2086
						if [ -n "${pkgs:-}" ]; then
							USE="$( # <- Syntax
									echo " ${USE} " |
										sed -r \
											-e 's/ python_targets_[^ ]+ / /g' \
											-e 's/ python_single_target_([^ ]+) / python_single_target_\1 python_targets_\1 /g' \
											-e 's/ \+/ /g ; s/^ \+// ; s/ \+$//'
								) openmp" \
							PYTHON_TARGETS="${PYTHON_SINGLE_TARGET}" \
						do_emerge --rebuild-defaults $( # <- Syntax
								echo "${pkgs}" |
									xargs -rn 1 |
									grep -Ev -- \
										'^>=dev-lang/python-exec-[0-9]' |
								xargs -r
							) || rc=${?}
						fi
						if [ $(( rc )) -ne 0 ]; then
							error "Stage 1b cleanup for root '${ROOT}': ${rc}"
							break
						fi

						# Once compatible consumers have been rebuilt, remove
						# packages whose current ebuild cannot use any destination
						# implementation before depcleaning the old interpreters.
						if [ -n "${python_obsolete_packages:-}" ]; then
							# shellcheck disable=SC2086
							do_emerge --depclean-defaults --verbose \
								${python_obsolete_packages} || rc=${?}
							if [ $(( rc )) -ne 0 ]; then
								error "Stage 1 obsolete package depclean: ${rc}"
								break
							fi
						fi

						# The unwanted interpreters require python-exec with
						# their targets enabled, so leave python-exec unchanged
						# above and remove the installed slots before
						# rebuilding it.
						remove_pkgs="$( # <- Syntax
								for arg in ${remove}; do
									arg="$( # <- Syntax
											echo "${arg}" |
												sed 's/^python_targets_python// ; s/_/./'
										)"
									if portageq has_version "${ROOT}" \
												"dev-lang/python:${arg}"
									then
										echo "dev-lang/python:${arg}"
									fi
								done |
									sort -u |
									xargs -r
								)"
						if [ -n "${remove_pkgs:-}" ]; then
							print "Python interpreter packages to remove:" \
									"'${remove_pkgs}'"
							# shellcheck disable=SC2086
							do_emerge --depclean-defaults --verbose \
								${remove_pkgs} || rc=${?}
							if [ $(( rc )) -ne 0 ]; then
								error "Stage 1 package depclean: ${rc}"
								break
							fi
						fi

						setenv USE "$( # <- Syntax
								echo "${USE} -tmpfiles" |
									xargs -rn 1 |
									grep -Ev \
										-e '^-?python_single_target_' \
										-e '^-?python_targets_' |
									xargs -r
							)"
						setenv PYTHON_TARGETS="${BUILD_PYTHON_TARGETS}"
						eval "$( # <- Syntax
							resolve_python_flags \
								"${USE}" \
								"${PYTHON_SINGLE_TARGET}" \
								"${PYTHON_TARGETS}"
						)"

						output
						output
						output "Resolved build variables for python cleanup stage 2 in ROOT '${ROOT}':"
						output '---------------------------------------------------'
						output
						(
							export SYSROOT="${ROOT}" PORTAGE_CONFIGROOT="${ROOT}"
							invalidate_portage_env_cache
							report_portage_environment
						) || die 'Unable to report Portage environment for python cleanup stage 2'

						# Keep the stage-1 package list, and add any packages
						# still built with the target flags due to be
						# removed...
						#
						for arg in ${USE}; do
							print "Checking for '${arg}' in '${remove}' ..."

							if echo "${remove}" | grep -qw -- "${arg}"; then
								pkgs="${pkgs:-} $( # <- Syntax
										find "${ROOT%"/"}/var/db/pkg/" \
												-mindepth 3 \
												-maxdepth 3 \
												-type f \
												-name 'USE' \
												-print0 |
											xargs -r0 grep -Flw -- "${arg}" |
											sed 's|^.*/var/db/pkg/|>=| ; s|/USE$||' |
											xargs -r
									)"
							fi
						done
						pkgs="${pkgs:-} $( # <- Syntax
								find "${ROOT%"/"}/var/db/pkg/dev-python/" \
										-mindepth 1 \
										-maxdepth 1 \
										-type d \
										-print |
									sed 's|^.*/var/db/pkg/|>=| ; s|/$||'
							)"
						if
									ROOT='/' \
									SYSROOT='/' \
									PORTAGE_CONFIGROOT='/' \
								portageq get_repos '/' |
									grep -Fq -- 'srcshelton'
						then
							pkgs="${pkgs:-} virtual/tmpfiles::srcshelton"
						fi
						pkgs="$( # <- Syntax
								echo "${pkgs}" |
									xargs -rn 1 |
									sort -V |
									uniq |
									xargs -r
							)"

						# shellcheck disable=SC2086
						do_emerge --rebuild-defaults --update --newuse ${pkgs} ||
							rc=${?}
						if [ $(( rc )) -ne 0 ]; then
							error "Stage 2 cleanup for root '${ROOT}': ${rc}"
							break
						fi

						# Running 'do_emerge --depclean-defaults' now complains
						# that app-crypt/libmd is a dependency of
						# net-misc/openssh, for ROOT '/build' - we could ignore
						# this, try to hide the message, or run the above
						# command twice...
						#
						if [ "${ROOT:-"/"}" = "${service_root:-}" ]; then
							do_emerge --depclean-defaults --verbose \
								net-misc/openssh app-crypt/libmd
						fi

						do_emerge --depclean-defaults --verbose || rc=${?}
						if [ $(( rc )) -ne 0 ]; then
							error "Stage 2 world depclean: ${rc}"
							break
						fi
					done  # for ROOT in $(...)

					exit ${rc}  # from subshell
				) || rc=${?}
				if [ $(( rc )) -ne 0 ]; then
					error "Cleaning old python targets failed: ${rc}"
				fi
			fi # [ -n "${remove:-}" ]
		fi # multiple python targets

		# TODO: The following package-lists are manually maintained :(
		#
		output
		output
		output "Final package cleanup for root '${ROOT}':"
		output '---------------------'
		echo
		do_emerge --unmerge-defaults \
			dev-build/meson dev-build/meson-format-array || output
		do_emerge --depclean-defaults dev-libs/icu app-portage/gemato || output
		# shellcheck disable=SC2046
		set -- $( find "${ROOT}"/var/db/pkg/dev-python/ \
				-mindepth 1 \
				-maxdepth 1 \
				-type d |
			rev |
			cut -d'/' -f 1-2 |
			rev |
			sed 's/^/>=/' |
			grep -Fv -e 'dev-python/pypy3' -e 'dev-python/gentoo-common'
		)
		if [ -n "${*:-}" ]; then
			do_emerge --depclean-defaults "${@:-}" || :
		fi

		validate_python_installation "final cleanup"

		if [ $(( rc )) -ne 0 ]; then
			error "Final package cleanup: ${rc}"
		else
			set +e
			output
			output "Checking news for ROOT='/' ..."
			ROOT='/' SYSROOT='/' LC_ALL='C' emerge --check-news
			ROOT='/' SYSROOT='/' LC_ALL='C' eselect --colour=yes news read |
				grep -Fv -- 'No news is good news.'
			if [ "${ROOT:-"/"}" != '/' ]; then
				printf '\n---\n'
				output
				output "Checking news for ROOT='${ROOT}' ..."
				LC_ALL='C' emerge --check-news
				LC_ALL='C' eselect --colour=yes news read |
					grep -Fv -- 'No news is good news.'
			fi
			output
			set -e
		fi

		# Try to remove any temporary copy of libgcc_s.so.1 which we might have
		# deployed to prevent breakages...
		#
		libgcc_root=''
		for libgcc_root in $(
					echo "${extra_root:-}" "${ROOT:-"/"}" "${SYSROOT:-}" \
							"${service_root:-}" |
						xargs -rn 1 |
						sort -u
				)
		do
			find "${libgcc_root%"/"}/usr/$(get_libdir)"/ \
				-name 'libgcc_s.so*' \
				-delete
		done
		unset libgcc_dir

		exit ${rc}
	;;
esac

#[ -n "${trace:-}" ] && set +o xtrace

# vi: set colorcolumn=80 foldmarker=()\ {,}\ \ #\  foldmethod=marker syntax=sh sw=4 ts=4:
