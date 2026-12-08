#! /bin/sh
# shellcheck disable=SC2034

if ! command -v container_engine_help >/dev/null 2>&1 ||
		! command -v container_engine_run >/dev/null 2>&1
then
	if ! [ -s ./common/container-engine-helpers.sh ]; then
		echo >&2 "FATAL: Cannot locate 'common/container-engine-helpers.sh'"
		exit 1
	fi
	# shellcheck disable=SC1091
	. ./common/container-engine-helpers.sh
fi

APPLE_CONTAINER_MIN_VERSION='1.4.1'
PODMAN_MIN_VERSION='3.4.4'
PODMAN_MACOS_MIN_VERSION='4.0.3'
CRUN_MIN_VERSION='1.0.0'
DOCKER_MIN_VERSION='18.06.0'
DOCKER_MIN_API_VERSION='1.38'
export APPLE_CONTAINER_MIN_VERSION PODMAN_MIN_VERSION
export PODMAN_MACOS_MIN_VERSION CRUN_MIN_VERSION
export DOCKER_MIN_VERSION DOCKER_MIN_API_VERSION

# Guard to ensure that we don't accidentally reset the values below through
# multiple inclusion - 'unset __COMMON_VARS_INCLUDED' if this is explcitly
# required...
#
if [ -z "${__COMMON_VARS_INCLUDED:-}" ]; then
	export __COMMON_VARS_INCLUDED=1

	# Alerting options...
	#
	mail_domain='localhost'
	mail_from="portage@${mail_domain}"
	mail_to='root@localhost'
	mail_mta='localhost'
	export mail_domain mail_from mail_to mail_mta

	# Set docker image names...
	#
	env_name='localhost/gentoo-env'
	stage3_name='localhost/gentoo-stage3'
	init_name='localhost/gentoo-init'
	base_name='localhost/gentoo-base'
	build_name='localhost/gentoo-build'
	export env_name stage3_name init_name base_name build_name

	# Allow for 'latest' tag to be overridden...
	#
	override_tag='latest'
	export override_tag

	# Set locations for inherited data...
	#
	stage3_flags_file='/usr/libexec/stage3_flags.sh'
	environment_file='/usr/libexec/environment.sh'
	export stage3_flags_file environment_file

	# Default environment-variable filter
	#
	environment_filter='^(declare -x|export) (COLUMNS|EDITOR|GENTOO_PROFILE|HOME|HOSTNAME|LESS(OPEN)?|LINES|LS_COLORS|(MAN)?PAGER|(OLD)?PWD|PATH|(|SYS|PORTAGE_CONFIG)ROOT|SHLVL|TERM)='
	export environment_filter

	# Set Containerfile, configuration, and entrypoint script relative
	# filesystem location...
	#
	# (N.B. This is different to 'base_name', above)
	#
	base_dir='gentoo-base'
	export base_dir
	if [ -L "${base_dir}" ]; then
		echo >&2 "WARN:  base_dir '${base_dir}' is a symlink, broken" \
			"behaviour may occur..."
	fi
	if ! [ -d "${base_dir}" ]; then
		#base_dir=''
		unset base_dir
	fi

	# Historically, 'log_dir' would have been simply "log" to create logs in
	# a subdirectory of the location the repo was checked-out to (or
	# potentially "${base_dir:+"${base_dir}/../"}log" if data had been
	# relocated), but this was becoming self-limiting and prevents builds
	# occurring from read-only repo checkouts.  Plus, the data being stored is
	# mostly portage build-logs (by volume).
	#
	portage_log_dir="${PORTAGE_LOGDIR:-"${PORT_LOGDIR:-"$( # <- Syntax
			command -v portageq >/dev/null 2>&1 &&
				portageq envvar PORTAGE_LOGDIR 2>/dev/null || :
		)"}"}"
	log_dir="${portage_log_dir:-"/var/log/portage"}/containers"
	unset portage_log_dir
	#
	# To retain previous functionality, uncomment:
	#
	#log_dir=''
	export log_dir

	# Set kernel build options - see https://docs.kernel.org/kbuild/kbuild.html
	# and 'make help'...
	#
	# Compiler (Pre-processor, Assembler, Linker, Rust) Flags
	#
	#KCPPFLAGS
	#KAFLAGS
	#KCFLAGS
	#KDOCFLAGS
	#AFLAGS_KERNEL
	#CFLAGS_KERNEL
	#AFLAGS_MODULE
	#CFLAGS_MODULE
	#LDFLAGS_MODULE
	#KRUSTFLAGS
	#RUSTFLAGS_KERNEL
	#RUSTFLAGS_MODULE
	#PROCMACROLDFLAGS
	#
	#HOSTCFLAGS
	#HOSTCXXFLAGS
	#HOSTLDLIBS
	#HOSTLDFLAGS
	#HOSTRUSTFLAGS
	#
	#USERCFLAGS
	#USERLDFLAGS
	#
	# Build-system Flags
	#
	#KBUILD_KCONFIG="Kconfig"
	#KBUILD_VERBOSE
	#KBUILD_EXTMOD
	#KBUILD_OUTPUT
	#KBUILD_EXTMOD_OUTPUT
	#KBUILD_EXTRA_WARN
	#KBUILD_ABS_SRCTREE
	#KBUILD_SIGN_PIN
	#KBUILD_MODPOST_WARN
	#KBUILD_MODPOST_NOFINAL
	#KBUILD_EXTRA_SYMBOLS
	#INSTALL_MOD_STRIP
	#IGNORE_DIRS
	#
	# Host Architecture and (Cross-)Compilation
	#
	#ARCH
	#KBUILD_DEBARCH
	#ALLSOURCE_ARCHS
	#CROSS_COMPILE
	#CF
	#LLVM
	#
	# Kernel Paths
	#
	#INSTALL_PATH="/boot"
	#INSTALLKERNEL="installkernel"
	#MODLIB="${INSTALL_MOD_PATH}/lib/modules/${KERNELRELEASE}"
	#INSTALL_MOD_PATH
	#INSTALL_HDR_PATH="${KBUILD_OUTPUT}/usr"
	#INSTALL_DTBS_PATH
	#
	# Settings for Repeatable Builds
	#
	#KBUILD_BUILD_TIMESTAMP="$(date -u)"
	#KBUILD_BUILD_USER="$(whoami)"
	#KBUILD_BUILD_HOST="$(hostname)"
	#
	export KCPPFLAGS KAFLAGS KCFLAGS KDOCFLAGS AFLAGS_KERNEL CFLAGS_KERNEL \
		AFLAGS_MODULE CFLAGS_MODULE LDFLAGS_MODULE KRUSTFLAGS \
		RUSTFLAGS_KERNEL RUSTFLAGS_MODULE PROCMACROLDFLAGS HOSTCFLAGS \
		HOSTCXXFLAGS HOSTLDLIBS HOSTLDFLAGS HOSTRUSTFLAGS USERCFLAGS \
		USERLDFLAGS KBUILD_KCONFIG KBUILD_VERBOSE KBUILD_EXTMOD KBUILD_OUTPUT \
		KBUILD_EXTMOD_OUTPUT KBUILD_EXTRA_WARN KBUILD_ABS_SRCTREE \
		KBUILD_SIGN_PIN KBUILD_MODPOST_WARN KBUILD_MODPOST_NOFINAL \
		KBUILD_EXTRA_SYMBOLS INSTALL_MOD_STRIP IGNORE_DIRS ARCH \
		KBUILD_DEBARCH ALLSOURCE_ARCHS CROSS_COMPILE CF LLVM INSTALL_PATH \
		INSTALLKERNEL MODLIB INSTALL_MOD_PATH INSTALL_HDR_PATH \
		INSTALL_DTBS_PATH KBUILD_BUILD_TIMESTAMP KBUILD_BUILD_USER \
		KBUILD_BUILD_HOST

	# Set platform-specific variables...
	#
	use_cpu_arch='' use_cpu_flags='' use_cpu_flags_raw=''
	target_cpu='' machine_arch=''
	cc_target_opts='' rust_target_opts=''
	compiler_family='gcc' cpu_target_source='model'
	cpu_exposed_features='' cpu_detected_use_flags=''
	cpu_target_baseline_flags='' cpu_target_missing=''
	description='' rpi_model=''
	# rpi-cm rpi-cm2 rpi-cm3 rpi-cm4s
	# rpi0 rpi02 rpi2 rpi3 rpi4 rpi400 rpi-cm4 rpi5 rpi-cm5 rpi500

	# shellcheck disable=SC1091
	. ./common/cpu-target.sh
	if ! command -v cpu_target_set_generic >/dev/null 2>&1; then
		echo >&2 "FATAL: Unable to source deterministic CPU-target helpers"
		exit 1
	fi

	machine_arch="$( uname -m )"
	case "${machine_arch:-}" in
		'aarch64'|'arm64'|'arm'*)
			use_cpu_arch='arm'
			;;
		'x86_64'|'amd64'|'i'?'86'|'x86')
			use_cpu_arch='x86'
			;;
	esac

	if ! cpu_exposed_features="$( cpu_target_proc_features )"; then
		cpu_flags_status=${?}
		echo >&2 "FATAL: Unable to read host CPU capabilities from" \
			"/proc/cpuinfo (status ${cpu_flags_status})"
		exit "${cpu_flags_status}"
	fi
	if command -v cpuid2cpuflags >/dev/null 2>&1; then
		if ! cpu_detected_use_flags="$( cpuid2cpuflags | cut -d':' -f 2- )"
		then
			cpu_flags_status=${?}
			echo >&2 "FATAL: cpuid2cpuflags failed while detecting Gentoo" \
				"CPU USE flags (status ${cpu_flags_status})"
			exit "${cpu_flags_status}"
		fi
	elif [ -n "${use_cpu_arch:-}" ]; then
		cpu_flags_repo='/var/db/repo/gentoo'
		cpu_flags_description="${cpu_flags_repo}/profiles/desc"
		cpu_flags_description="${cpu_flags_description}/cpu_flags_"
		cpu_flags_description="${cpu_flags_description}${use_cpu_arch}.desc"
		cpu_flags_status=0
		# A non-Gentoo host may have neither 'cpuid2cpuflags' nor Portage
		# metadata.  Keep that fallback optional, but enforce it once the
		# Gentoo repository or host tooling says that its description should be
		# available.
		if [ -e "${cpu_flags_description}" ] ||
				[ -L "${cpu_flags_description}" ]
		then
			if ! cpu_detected_use_flags="$( # <- Syntax
						cpu_target_gentoo_flags "${cpu_exposed_features}" \
							"${cpu_flags_description}"
					)"
			then
				cpu_flags_status=${?}
			fi
		elif command -v portageq >/dev/null 2>&1 ||
				[ -d "${cpu_flags_repo}" ] ||
				[ -L "${cpu_flags_repo}" ]
		then
			cpu_flags_status=66 # EX_NOINPUT "cannot open input"
		fi
		if [ "${cpu_flags_status}" -ne 0 ]; then
			echo >&2 "FATAL: Unable to derive Gentoo CPU USE flags from" \
				"'${cpu_flags_description}' (status ${cpu_flags_status})"
			echo >&2 "FATAL: Verify that this profile description is present," \
				"readable, non-empty, and well-formed"
			exit "${cpu_flags_status}"
		fi
	fi
	unset cpu_flags_description cpu_flags_repo cpu_flags_status

	if [ -n "${CPU_OVERRIDE:-}" ]; then
		cpu_target_source='override'
		 case "${CPU_OVERRIDE}" in
			'rpi02'|'Raspberry Pi Zero 2')
				description='x: Raspberry Pi Zero 2 W x'
				override_tag='rpi02'
				;;
			*)
				echo >&2 "FATAL: Unknown CPU override '${CPU_OVERRIDE}'"
				exit 1
				;;
		esac
		echo >&2 "WARN:  Using CPU override '$(
				echo "${description}" | sed 's/^x: // ; s/ x$//'
			)'"
	else
		# N.B. 'uname -s' returns 'Linux' in Darwin podman-machine...
		if [ "$( uname -s )" = 'Darwin' ]; then
			description="$(
				sysctl -n machdep.cpu.brand_string 2>/dev/null || uname -m
			)"
		elif [ -s /sys/firmware/devicetree/base/model ]; then
			description="$( # <- Syntax
				printf ': '
				tr -d '\0' < /sys/firmware/devicetree/base/model
			)" || :
		elif [ -s /proc/device-tree/model ]; then
			description="$( # <- Syntax
				printf ': '
				tr -d '\0' < /proc/device-tree/model
			)" || :
		else
			description="$( # <- Syntax
				grep -E '(model name|Raspberry)' /proc/cpuinfo |
					sort |
					tail -n 1
			)" || :
		fi
		if [ -z "${description:-}" ]; then
			# TODO: Is this a good UID to use (without further checks)?
			description="$( # <- Syntax
				grep -F 'CPU part' /proc/cpuinfo |
					sort |
					tail -n 1
			)" || :
		fi
		if [ -z "${description:-}" ] || echo "${description}" | grep -q '0x0\+'
		then
			description="$( # <- Syntax
				grep -F \
							-e 'CPU implementer' \
							-e 'CPU architecture' \
						/proc/cpuinfo |
					sort -r |
					uniq |
					cut -d':' -f 2 |
					awk '{print $1}' |
					xargs -r
			)" || :
		fi
	fi

	# These named targets were originally derived by comparing GCC target and
	# parameter dumps for each processor.  Keep them explicit so builds remain
	# portable across package-cache users and distributed compiler workers.
	case "${description:-}" in
		*': Intel(R) Atom(TM) CPU '*' 330 '*' @ '*)
			use_cpu_arch='x86'
			use_cpu_flags='mmx mmxext sse sse2 sse3 ssse3'
			target_cpu='bonnell'
			cc_target_opts="-march=${target_cpu}"
			rust_target_opts="-C target-cpu=${target_cpu}" ;;
		*': Intel(R) Core(TM) i3-21'*' CPU @ '*)
			use_cpu_arch='x86'
			use_cpu_flags='avx mmx mmxext pclmul popcnt sse sse2 sse3 sse4_1 sse4_2 ssse3'
			target_cpu='sandybridge'
			cc_target_opts="-march=${target_cpu}"
			rust_target_opts="-C target-cpu=${target_cpu}" ;;
		*': Intel(R) Core(TM) i5-24'*' CPU @ '*)
			use_cpu_arch='x86'
			use_cpu_flags='aes avx mmx mmxext pclmul popcnt sse sse2 sse3 sse4_1 sse4_2 ssse3'
			target_cpu='sandybridge'
			cc_target_opts="-march=${target_cpu} -maes"
			rust_target_opts="-C target-cpu=${target_cpu}" ;;
		*': Intel(R) Xeon(R) CPU E5-'*' v2 @ '*)
			use_cpu_arch='x86'
			use_cpu_flags='aes avx f16c mmx mmxext pclmul popcnt rdrand sse sse2 sse4_1 sse4_2 ssse3'
			target_cpu='ivybridge'
			cc_target_opts="-march=${target_cpu} -maes"
			rust_target_opts="-C target-cpu=${target_cpu}" ;;
		*': Intel(R) Xeon(R) CPU E3-'*' v5 @ '*)
			use_cpu_arch='x86'
			use_cpu_flags='aes avx avx2 f16c fma3 mmx mmxext pclmul popcnt rdrand sse sse2 sse3 sse4_1 sse4_2 ssse3'
			target_cpu='skylake'
			cc_target_opts="-march=${target_cpu} -mabm"
			rust_target_opts="-C target-cpu=${target_cpu}" ;;
		*': Intel(R) Xeon(R) Platinum 8370C CPU @ '*)
			use_cpu_arch='x86'
			use_cpu_flags='aes avx avx2 avx512_bitalg avx512_vbmi2 avx512_vnni avx512_vpopcntdq avx512bw avx512cd avx512dq avx512f avx512ifma avx512vbmi avx512vl bmi1 bmi2 f16c fma3 mmx mmxext pclmul popcnt rdrand sha sse sse2 sse3 sse4_1 sse4_2 ssse3 vpclmulqdq'
			target_cpu='icelake-server'
			cc_target_opts="-march=${target_cpu}"
			rust_target_opts="-C target-cpu=${target_cpu}" ;;

		*': AMD G-T40E '*)
			use_cpu_arch='x86'
			use_cpu_flags='mmx mmxext popcnt sse sse2 sse3 sse4a ssse3'
			target_cpu='btver1'
			cc_target_opts="-march=${target_cpu}"
			rust_target_opts="-C target-cpu=${target_cpu}" ;;
		*': AMD GX-412TC '*)
			use_cpu_arch='x86'
			use_cpu_flags='aes avx f16c mmx mmxext pclmul popcnt sse sse2 sse3 sse4_1 sse4_2 sse4a ssse3'
			target_cpu='btver2'
			cc_target_opts="-march=${target_cpu}"
			rust_target_opts="-C target-cpu=${target_cpu}" ;;
		*': AMD EPYC 7R32')
			use_cpu_arch='x86'
			use_cpu_flags='aes avx avx2 f16c fma3 mmx mmxext pclmul popcnt rdrand sha sse sse2 sse3 sse4_1 sse4_2 sse4a ssse3'
			target_cpu='znver2'
			cc_target_opts="-march=${target_cpu}"
			rust_target_opts="-C target-cpu=${target_cpu}" ;;
		*': AMD EPYC 7763 64-Core Processor'*)
			use_cpu_arch='x86'
			use_cpu_flags='aes avx avx2 f16c fma3 mmx mmxext pclmul popcnt rdrand sha sse sse2 sse3 sse4_1 sse4_2 sse4a ssse3 vaes vpclmulqdq'
			target_cpu='znver3'
			cc_target_opts="-march=${target_cpu}"
			rust_target_opts="-C target-cpu=${target_cpu}" ;;
		*': AMD EPYC 9R14')
			use_cpu_arch='x86'
			use_cpu_flags='aes avx avx2 avx512_bf16 avx512_bitalg avx512_vbmi2 avx512_vnni avx512_vpopcntdq avx512bw avx512cd avx512dq avx512f avx512ifma avx512vbmi avx512vl f16c fma3 mmx mmxext pclmul popcnt rdrand sha sse sse2 sse3 sse4_1 sse4_2 sse4a ssse3 vpclmulqdq'
			target_cpu='znver4'
			cc_target_opts="-march=${target_cpu}"
			rust_target_opts="-C target-cpu=${target_cpu}" ;;

		# ARM CPUs: Only sci-libs/blis seems to make use of v{x} flags, and
		# v9 isn't yet referenced (although 'sve' is...)
		#
		# See https://gcc.gnu.org/onlinedocs/gcc/AArch64-Options.html for
		# possible extensions:
		#
		# crypto implies aes, sha2, and simd, which implies fp.
		# nofp implies nosimd, which implies nocrypto, noaes and nosha2
		#
		# Defaults:
		#   armv8-a   - fp, simd;
		#   armv8.1-a - crc, lse, rdma(*),;
		#   armv8.3-a - pauth, fcma, jscvt
		#   armv8.4-a - flagm, fp16fml [1], dotprod, rcpc2;
		#   armv8.5-a - sb, ssbs, predres, frintts, flagm2;
		#   armv8.6-a - i8mm [2], bf16 [2];
		#   armv8.7-a - wfxt, xs;
		#   armv8.8-a - mops;
		#   armv9-a   - nomops, noxs, nowfxt, nobf16, noi8mm, sve, sve2
		#   armv9.1-a - i8mm [2], bf16 [2];
		#   armv9.2-a - wfxt, xs;
		#   armv9.3-a - mops;
		#   armv9.4-a - sve2p1;
		#   armv9.5-a - cpa, faminmax, lut.
		#
		#   manual    - crypto, fp16, rcpc, aes, sha2, sha3 [1], sm4 [1],
		#               profile, rng [2], memtag [2], sve2-bitperm,
		#               sve2-sm4, sve2-aes, sve2-sha3, tme, f32mm [2],
		#               f64mm [2], ls64, cssc, sme [3], sme-i16i64,
		#               sme-f64f64, sme2, sme-b16b16, sme-f16f16, sme2p1,
		#               lse128, d128, gcs [4], the [5], rcpc3, fp8, fp8fma,
		#               ssve-fp8fma, fp8dot4, ssve-fp8dot4, fp8dot2,
		#               ssve-fp8dot2, sve-b16b16 [6].
		#
		#   (*) No, not that one: 'Round Double Multiply Accumulate'
		#   [1] armv8.2-a and above only
		#   [2] armv8.5-a and above only
		#   [3] only supported with sve2 enabled
		#   [4] armv9.4-a and above only
		#   [5] armv8.9-a/armv9.4-a and above only
		#   [6] No effect unless sve2 or sme enabled
		#
		*': Raspberry Pi Zero W Rev 1.1'*)
			# ARMv6, 32bit
			# Features: half thumb fastmult vfp edsp java tls
			# ARM11: armv6(+thumb2,security)
			use_cpu_arch='arm'
			use_cpu_flags='edsp thumb vfp v4 v5 v6'
			target_cpu='arm1176jzf-s'
			cc_target_opts="-mcpu=${target_cpu} -mfpu=vfp"
			rust_target_opts="-C target-cpu=${target_cpu}"
			rpi_model='rpi0' ;;
		*': Raspberry Pi 2 '*)
			# ARMv7, 32bit
			# Features: half thumb fastmult vfp edsp neon vfpv3 tls vfpv4
			#           idiva idivt vfpd32 lpae evtstrm
			# A7: armv7-a, "Apollo"
			use_cpu_arch='arm'
			use_cpu_flags='edsp neon thumb vfp vfpv3 vfpv4 vfp-d32 v4 v5 v6 v7 thumb2'
			target_cpu='cortex-a7'
			cc_target_opts="-mcpu=${target_cpu} -mfpu=neon-vfpv4 -mneon-for-64bits -mthumb"
			rust_target_opts="-C target-cpu=${target_cpu}"
			rpi_model='rpi2' ;;
		*': Raspberry Pi 3 '*|*': Raspberry Pi Zero 2 W '*)
			# ARMv8, 64bit (no longer needs '-mneon-for-64bits', '-mfpu=*')
			# Features: half thumb fastmult vfp edsp neon vfpv3 tls vfpv4
			#           idiva idivt vfpd32 lpae evtstrm crc32
			# A7: armv7-a, "Apollo"
			use_cpu_arch='arm'
			use_cpu_flags='edsp neon thumb vfp vfpv3 vfpv4 vfp-d32 crc32 v4 v5 v6 v7 thumb2'
			target_cpu='cortex-a53'
			cc_target_opts="-mcpu=${target_cpu}+crc"
			rust_target_opts="-C target-cpu=${target_cpu}"
			case "${description}" in
				*': Raspberry Pi 3 '*)
					rpi_model='rpi3' ;;
				*': Raspberry Pi Zero 2 W '*)
					rpi_model='rpi02' ;;
			esac ;;
		*': Raspberry Pi 4 '*|*': Raspberry Pi Compute Module 4 '*)
			# Features: half thumb fastmult vfp edsp neon vfpv3 tls vfpv4
			#           idiva idivt vfpd32 lpae evtstrm crc32
			# Features: fp asimd evtstrm crc32 cpuid
			# A72: armv8-a, "Maya"
			use_cpu_arch='arm'
			use_cpu_flags='edsp neon thumb vfp vfpv3 vfpv4 vfp-d32 crc32 v4 v5 v6 v7 v8 thumb2'
			target_cpu='cortex-a72'
			cc_target_opts="-mcpu=${target_cpu}+crc"
			rust_target_opts="-C target-cpu=${target_cpu}"
			case "${description}" in
				*': Raspberry Pi 4 '*)
					rpi_model='rpi4' ;;
				*': Raspberry Pi Compute Module 4 '*)
					rpi_model='rpi-cm4' ;;
			esac ;;
		*': Raspberry Pi 400 '*)
			# Features: fp asimd evtstrm crc32 cpuid
			# A72: armv8-a, "Maya"
			use_cpu_arch='arm'
			use_cpu_flags='edsp neon thumb vfp vfpv3 vfpv4 vfp-d32 crc32 v4 v5 v6 v7 v8 thumb2'
			target_cpu='cortex-a72'
			cc_target_opts="-mcpu=${target_cpu}+crc"
			rust_target_opts="-C target-cpu=${target_cpu}"
			rpi_model='rpi400' ;;
		*': Raspberry Pi 5 '*)
			# Features: fp asimd evtstrm aes pmull sha1 sha2 crc32 atomics
			#           fphp asimdhp cpuid asimdrdm lrcpc dcpop asimddp
			# A76: armv8.2-a(+crypto,dotprod,sb,ssbs)?, "Enyo"
			use_cpu_arch='arm'
			use_cpu_flags='edsp neon thumb vfp vfpv3 vfpv4 vfp-d32 aes sha1 sha2 crc32 asimddp v4 v5 v6 v7 v8 thumb2'
			target_cpu='cortex-a76'
			cc_target_opts="-mcpu=${target_cpu}+crypto"
			rust_target_opts="-C target-cpu=${target_cpu}"
			rpi_model='rpi5' ;;
		*': Raspberry Pi 500 '*)
			# Features: fp asimd evtstrm aes pmull sha1 sha2 crc32 atomics
			#           fphp asimdhp cpuid asimdrdm lrcpc dcpop asimddp
			# A76: armv8.2-a(+crypto,dotprod,sb,ssbs)?, "Enyo"
			use_cpu_arch='arm'
			use_cpu_flags='edsp neon thumb vfp vfpv3 vfpv4 vfp-d32 aes sha1 sha2 crc32 asimddp v4 v5 v6 v7 v8 thumb2'
			target_cpu='cortex-a76'
			cc_target_opts="-mcpu=${target_cpu}+crypto"
			rust_target_opts="-C target-cpu=${target_cpu}"
			rpi_model='rpi500' ;;

		*': Mixtile Blade 3'*|*': Rockchip RK3588')
			# ARMv8, big.LITTLE
			# Features: fp asimd evtstrm aes pmull sha1 sha2 crc32 atomics
			#           fphp asimdhp cpuid asimdrdm lrcpc dcpop asimddp
			# A76: armv8.2-a(+crypto,dotprod,sb,ssbs)?, "Enyo"
			# A55: armv8.2-a, "Ananke"
			use_cpu_arch='arm'
			use_cpu_flags='edsp neon thumb vfp vfpv3 vfpv4 vfp-d32 aes sha1 sha2 crc32 asimddp v4 v5 v6 v7 v8 thumb2'
			target_cpu='cortex-a76.cortex-a55'
			cc_target_opts="-mcpu=${target_cpu}+crypto"
			# Unlike gcc, clang/rust don't support heterogeneous systems
			# and so the best we can do is to optimise for the smallest
			# LITTLE core(s) and above, with a potential under-optimisation
			# of the big cores...
			rust_target_opts="-C target-cpu=${target_cpu#*"."}" ;;

		*': 0xd81'|*': Radxa Orion O6'*|*': CIX P1 '*|*': SKY1'*)
			# N.B. In the default CIX patches, 'SKY1' is followed by whitespace
			#
			# ARMv9, big.LITTLE
			# Features: fp asimd evtstrm aes pmull sha1 sha2 crc32 atomics
			#           fphp asimdhp cpuid asimdrdm jscvt fcma lrcpc dcpop
			#           sha3 sm3 sm4 asimddp sha512 sve asimdfhm dit uscat
			#           ilrcpc flagm ssbs sb paca pacg dcpodp sve2 sveaes
			#           svepmull svebitperm svesha3 svesm4 flagm2 frint
			#           svei8mm svebf16 i8mm bf16 dgh bti ecv afp wfxt
			# N.B. A520 cores have no Statistical Profiling Extension (SPE)
			#      support.
			# A720: armv9.2-a, "Hunter"
			# A520: armv9.2-a, "Hayes"
			use_cpu_arch='arm'
			use_cpu_flags='edsp neon thumb vfp vfpv3 vfpv4 vfp-d32 aes sha1 sha2 crc32 sm4 asimddp sve sve2 i8mm v4 v5 v6 v7 v8 thumb2'
			use_cpu_flags="${use_cpu_flags} asimdhp fphp svei8mm v9"
			target_cpu='cortex-a720'
			#cc_target_opts="-march=armv9.2-a+crypto+sha3+sve2-aes+sve2-bitperm+sve2-sha3+sm4+sve2-sm4 -mtune=${target_cpu}"
			cc_target_opts="-march=armv9.2-a+crypto+sha3+sve2-sha3+sm4+sve2-sm4 -mtune=${target_cpu}"
			# Unlike gcc, clang/rust don't support heterogeneous systems
			# and so the best we can do is to optimise for the smallest
			# LITTLE core(s) and above, with a potential under-optimisation
			# of the big cores, or optimise for the (greater number of) big
			# cores and accept that rust code may run poorly on the LITTLE
			# cores.
			rust_target_opts="-C target-cpu=${target_cpu}" ;;

		*': 0xd07'|'0x61 8'|'Apple M1'*)
			# M1: armv8.4-a, "Firestorm" & "Icestorm"
			use_cpu_arch='arm'
			use_cpu_flags='aes crc32 sha1 sha2'
			target_cpu='apple-m1'
			cc_target_opts='-march=armv8.4-a'
			# Requires GCC15+
			#cc_target_opts="-mcpu=${target_cpu}"
			rust_target_opts="-C target-cpu=${target_cpu}" ;;
		*': 0xd0c'|'Ampere Altra'*)
			# Neoverse N1 ("Ares"): armv8.2-a, "Altra"
			use_cpu_arch='arm'
			use_cpu_flags='edsp neon thumb vfp vfpv3 vfpv4 vfp-d32 aes sha1 sha2 crc32 asimddp v4 v5 v6 v7 v8 thumb2'
			target_cpu='neoverse-n1'
			cc_target_opts="-mcpu=${target_cpu}"
			rust_target_opts="-C target-cpu=${target_cpu}" ;;
		*': 0xd49')
			# Microsoft Azure Cobalt 100 identifies as part 0xd49 and is
			# handled by Linux and LLVM as a Neoverse N2.  The stage3 GCC
			# probe resolves any runtime feature masking.
			use_cpu_arch='arm'
			use_cpu_flags='edsp neon neon-fp16 thumb vfp vfpv3 vfpv4 vfp-d32 aes sha1 sha2 crc32 sm4 asimd asimddp asimdfhm asimdhp sve sve2 i8mm v4 v5 v6 v7 v8 thumb2'
			target_cpu='neoverse-n2'
			cc_target_opts="-mcpu=${target_cpu}"
			rust_target_opts="-C target-cpu=${target_cpu}" ;;
		*': 0xd40'|'AWS Graviton 3'*)
			# Neoverse V1 ("Zeus"): armv8.4-a, "Graviton 3"
			use_cpu_arch='arm'
			use_cpu_flags='edsp neon thumb vfp vfpv3 vfpv4 vfp-d32 aes sha1 sha2 crc32 sm4 asimddp sve i8mm v4 v5 v6 v7 v8 thumb2'
			target_cpu='neoverse-v1'
			# For <GCC11, <clang14:
			#cc_target_opts='-march=zeus+crypto+sha3+sm4+nodotprod+noprofile+nossbs -mcpu=zeus'
			cc_target_opts="-mcpu=${target_cpu}"
			rust_target_opts="-C target-cpu=${target_cpu}" ;;
		*': 0xd4f')
			# Neoverse V2 ("Demeter"): armv9.0-a
			use_cpu_arch='arm'
			# Requires GCC13+, clang16+
			target_cpu='neoverse-v2'
			cc_target_opts="-mcpu=${target_cpu}"
			rust_target_opts="-C target-cpu=${target_cpu}"

			# We're at the limit of the data we can get from /proc/cpuinfo,
			# so let's see whether this is enough of a differentiator
			# before having to parse the output of 'lscpu'...
			#
			case "$( # <- Syntax
						grep -- 'CPU revision' /proc/cpuinfo |
							sort |
							uniq |
							cut -d':' -f 2 |
							awk '{print $1}'
					)" in
				'0')
					# "Grace" GH200 (via qemu)
					use_cpu_flags='edsp neon thumb vfp vfpv3 vfpv4 vfp-d32 aes sha1 sha2 crc32 sm4 asimddp sve i8mm v4 v5 v6 v7 v8 thumb2'
					use_cpu_flags="${use_cpu_flags} v9"
					cc_target_opts="-mcpu=${target_cpu}+crypto+sve2-sm4+sve2-aes+sve2-sha3+norng+nomemtag+nopredres"
					;;
				'1')
					# "Graviton 4"
					use_cpu_flags='edsp neon thumb vfp vfpv3 vfpv4 vfp-d32 aes sha1 sha2 crc32 asimddp sve i8mm v4 v5 v6 v7 v8 thumb2'
					use_cpu_flags="${use_cpu_flags} v9"
					cc_target_opts="-mcpu=${target_cpu}+crc+sve2-aes+sve2-sha3+nossbs"
					;;
			esac
			;;
		*)
			cpu_target_source='generic'
			description="$( # <- Syntax
				echo "${description}" |
					cut -d':' -f 2- |
					sed 's/^\s*// ; s/\s*$//'
			)"
			;;
	esac

	if [ "${cpu_target_source}" = 'model' ] &&
			[ -n "${cpu_exposed_features:-}" ]
	then
		cpu_target_missing="$( # <- Syntax
			cpu_target_missing_features "${cpu_exposed_features}" \
				"$( cpu_target_required_features \
					"${target_cpu}" "${cc_target_opts}" \
					"${use_cpu_flags}" "${use_cpu_arch}" )"
		)"
		if [ -n "${cpu_target_missing}" ]; then
			echo >&2 "WARN:  CPU model '${target_cpu}' requires features" \
				"'${cpu_target_missing}' which the build runner does not expose;" \
				"using a portable target"
			cpu_target_source='generic-masked'
			target_cpu='' cc_target_opts='' rust_target_opts=''
			use_cpu_flags=''
		fi
	fi

	if [ -z "${target_cpu:-}" ]; then
		cpu_target_set_generic "${machine_arch}" || exit ${?}
		use_cpu_flags="$( # <- Syntax
			cpu_target_normalize_words \
				"${cpu_target_baseline_flags:-} ${cpu_detected_use_flags:-}"
		)"
		echo >&2 "WARN:  CPU '${description:-unknown}' has no safe named" \
			"build target; using portable compiler target '${cc_target_opts}'" \
			"and Rust target '${rust_target_opts}'"
	elif [ -z "${use_cpu_flags:-}" ] &&
			[ -n "${cpu_detected_use_flags:-}" ]
	then
		use_cpu_flags="${cpu_detected_use_flags}"
	fi
	unset description cpu_target_baseline_flags cpu_target_missing

	if [ -n "${use_cpu_flags:-}" ]; then
		use_cpu_flags_raw="${use_cpu_flags}"
		use_cpu_flags="$( # <- Syntax
			echo "${use_cpu_flags_raw}" |
				sed "s/^/cpu_flags_${use_cpu_arch:-"x86"}_/ ; s/ / cpu_flags_${use_cpu_arch:-"x86"}_/g"
		)"
	fi

	# Enable cet on ARM64 (actually BTI [Branch Target Authentication, from
	# ARMv8.5-A] and PAC [Pointer Authentication, from ARMv8.3-A], harmless if
	# an earlier ABI) and conditionally on AMD64 ...
	case "${machine_arch:-}" in
		'x86_64'|'amd64')
			if grep -Fiqw 'cet' /proc/cpuinfo; then
				use_cpu_flags="cet${use_cpu_flags:+" ${use_cpu_flags}"}"
			fi
			;;
		'aarch64'|'arm64')
			use_cpu_flags="cet${use_cpu_flags:+" ${use_cpu_flags}"}"
			;;
	esac

	unset machine_arch

	export use_cpu_arch use_cpu_flags use_cpu_flags_raw \
		target_cpu compiler_family cpu_target_source \
		cc_target_opts rust_target_opts cpu_exposed_features
	# $(( ... )) should evaluate to zero if the variable is unset
	# shellcheck disable=SC2153
	if [ -n "${debug:-}" ] && [ $(( DEBUG )) -ne 0 ]; then
		cpu_flags="$(
				echo "CPU_FLAGS_${use_cpu_arch:-"x86"}" |
					tr '[:lower:]' '[:upper:]'
			)"
		echo >&2 "DEBUG: Resolved CPU build profile:" \
			"${cpu_flags}='$use_cpu_flags_raw'," \
			"target_cpu='${target_cpu}', source='${cpu_target_source}'," \
			"compiler='${cc_target_opts}', rust='${rust_target_opts}'"
	fi

	#
	# End platform-specific variables

	# Define essential USE flags
	#
	# WARNING: Any values defined here will be written into container
	#          environment, meaning that they will not be able to be modified
	#          without changing the portage USE-flag order of precadence, which
	#          has other knock-on effects.
	#          Since there are some builds which bring in sizable dependencies
	#          when USE="ssl" is active but will never be communicating outside
	#          their container or over any network (principally because
	#          pacakges depend upon virtual/mta but will actually be using
	#          'postfix' in their own container rather than any container-local
	#          binaries) then we may wish not to force this flag here...
	#
	#  dev-lang/perl:			 perl_features_ithreads
	#  dev-libs/openssl:		 asm ktls ~tls-heartbeat~ ~zlib~
	#  llvm-core/clang-common:	[cet]
	#  net-misc/curl:			~curl_ssl_openssl~
	#  sys-apps/busybox:		 mdev
	#  sys-apps/portage:		 native-extensions
	#  sys-devel/binutils		[cet]
	# (sys-devel/gcc:			[cet] ~nptl~ ssp)
	#  sys-libs/binutils-libs	[cet]
	#  sys-libs/glibc			[cet] multiarch ssp
	# (General:					 ipv6 ~openssl~ split-usr ~ssl~ threads)
	#
	use_essential="${rpi_model:+"raspberrypi ${rpi_model} "}asm ipv6 perl_features_ithreads ktls mdev multiarch native-extensions split-usr ssp threads${use_cpu_flags:+" ${use_cpu_flags}"}"
	export use_essential
	# gentoo-build-kernel.docker uses '${rpi_model}'...
	#unset rpi_model
	export rpi_model

	# Even though we often want a minimal set of flags, gcc's flags are
	# significant since they may affect the compiler facilities available to
	# all packages built later...
	#
	# N.B. USE='graphite' pulls-in dev-libs/isl which we don't want for host
	#      packages, but is reasonable for build-containers.
	#
	# FIXME: Source these flags from package.use
	#
	use_essential_gcc="default-stack-clash-protection default-znow graphite -jit nptl openmp pch pie -sanitize ssp -vtv zstd"
	export use_essential_gcc

	# Use pypy on supported platforms with sufficient memory...
	#
	# N.B. There are three versions of pypy in the current portage tree:
	#
	#        2.7  -  dev-python/pypy-exe,
	#                dev-python/pypy-exe-bin;
	#        3.10 -  dev-python/pypy3,
	#                dev-python/pypy3_10-exe,
	#                dev-python/pypy3_10-exe-bin;
	#        3.11+ - dev-lang/pypy,
	#                dev-lang/pypy3-exe,
	#                dev-lang/pypy3-exe-bin
	#
	case "$( uname -m )" in
		x86_64|i686)
			: $(( memtotal = $( # <- Syntax
					grep -m 1 'MemTotal:' /proc/meminfo |
						awk '{print $2}'
				) / 1024 / 1024 ))
			# memtotal is rounded-down, so 4GB systems have a memtotal of 3...
			if [ $(( memtotal )) -ge 4 ]; then
				# Enable pypy support for Portage accleration of ~35%!
				pkg_pypy="dev-lang/pypy"
				pkg_pypy_use="bzip2 jit"
				#pkg_pypy_post_remove="dev-lang/python:2.7"
				# Update: dev-python/pypy3_10-exe-7.3.12_p2 now requires 10GB
				#         RAM in order to build successfully :(
				if [ $(( memtotal )) -gt 9 ]; then
					#pkg_pypy="${pkg_pypy} dev-python/pypy3_10-exe"
					pkg_pypy="${pkg_pypy} dev-lang/pypy3-exe"
				else
					# On a system with 4GB of memory and python3.11, the
					# install process for dev-python/pypy3-7.3.11_p1 now hangs
					# indefinitely after issuing a message reading:
					#concurrent.futures.process.BrokenProcessPool: A process in the process pool was terminated abruptly while the future was running or pending.
					#pkg_pypy="${pkg_pypy} dev-python/pypy3_10-exe-bin"
					pkg_pypy="${pkg_pypy} dev-lang/pypy3-exe-bin"
					pkg_pypy_use="${pkg_pypy_use} low-memory"
				fi
				export pkg_pypy pkg_pypy_use pkg_pypy_post_remove
			fi
			unset memtotal
			;;
	esac

	# Colour options!
	#
	bold="$( printf '\e[1m' )"
	red="$( printf '\e[31m' )"
	green="$( printf '\e[32m' )"
	blue="$( printf '\e[34m' )"
	purple="$( printf '\e[35m' )"
	# Place 'reset' last to prevent coloured xtrace output!
	reset="$( printf '\e[0m' )"
	export bold red green blue purple reset

	# Export portage job-control variables...
	#
	: $(( jobs = $( nproc ) ))
	: $(( load = jobs ))
	if [ $(( jobs )) -ge 2 ]; then
		: $(( load = load - 1 ))

		if command -v dc >/dev/null 2>&1; then
			jobs="$( echo "${jobs} 0.75 * p" | dc | cut -d'.' -f 1 )"
		else
			: $(( jobs = jobs - 1 ))
		fi
	fi
	export JOBS="${EMERGE_JOBS:-"${jobs}"}"
	export MAXLOAD="${EMERGE_MAXLOAD:-"${load}.00"}"
	unset load jobs

	# Set build targets for multi-SLOT packages...
	#
	python_default_target='python3_14'
	export python_default_target

	php_default_target='php8-3'
	export php_default_target

	# Finally, execute any user-overrides which might exist!
	#
	if [ -s ./local.sh ]; then
		# shellcheck disable=SC1091
		. ./local.sh
	elif [ -s ./common/local.sh ]; then
		# shellcheck disable=SC1091
		. ./common/local.sh
	fi

	# Resolve the engine only after local overrides have established the image
	# names and tag used to compare existing pipelines.
	#
	if ! [ -s ./common/container-engine.sh ]; then
		echo >&2 "FATAL: Cannot locate 'common/container-engine.sh'"
		exit 1
	fi
	_command=''
	_container_engine=''
	# shellcheck disable=SC1091
	. ./common/container-engine.sh

	# Allow a separate image directory for persistent images...
	#store="$( $_command system info | grep -F 'overlay.imagestore:' | cut -d':' -f 2- | awk '{print $1}' )"
	#if [ -n "${store}" ]; then
	#	export IMAGE_ROOT="${store}"
	#	store="$( $_command system info | grep -- 'graphRoot:' | cut -d':' -f 2- | awk '{print $1}' )"
	#	if [ -n "${store}" ]; then
	#		export GRAPH_ROOT="${store}"
	#	fi
	#fi
	#unset store

	# Set the engine's build-only temporary directory.  Apple 'container' does
	# not expose Docker/Podman-style storage information and does not need this
	# override.
	#
	if [ "$( uname -s )" != 'Darwin' ]; then
		_graphroot=''
		_output="$(
			container_engine_run "${_command}" system info 2>/dev/null
		)" || :
		_graphroot="$(
			printf '%s\n' "${_output}" |
				grep -E -- '(graphRoot|Docker Root Dir):' |
				cut -d':' -f 2- |
				awk '{print $1}'
		)" || :

		if [ -n "${PODMAN_TMPDIR:-}" ]; then
			[ -z "${debug:-}" ] || [ $(( DEBUG )) -eq 0 ] ||
				echo >&2 "DEBUG: Setting PODMAN_TMPDIR ('${PODMAN_TMPDIR}')" \
					"as temporary directory ..."
		elif [ -z "${_graphroot:-}" ]; then
			echo >&2 "FATAL: Cannot determine ${_container_engine} root" \
				"directory"
			exit 1
		fi

		container_engine_configure_tmpdir "${_graphroot}" || exit ${?}
		unset _graphroot _output
	fi
fi

# vi: set colorcolumn=80 nowrap sw=4 ts=4:
