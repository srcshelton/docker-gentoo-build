# Build a Gentoo Base System in a Container

Run `./gentoo-init.docker` to fetch the latest Gentoo stage3 image and use this
to construct a new `@system` image, intended to act as the base upon which to
build further binary packages.

**Be warned that this process may take several hours even with all dependent
packages pre-built as binaries**.

`./gentoo-build-pkg.docker <package...>` will then use the resulting image to
build the specified package(s) and store them persistently on the host as
(by default) `.gpkg.tar` binary packages.

Gentoo's Portage allows many configuration files beneath `/etc/portage/` to be
represented as a single file, or as multiple files within a directory of the
same name.  Due to the need to merge elements from the host and elements from
the build-system, the container build process requires some of these
configuration elements to be stored in directories.  If changes need to be made
on the host system then the build process will advise of the fix required.

The file `gentoo-base/etc/portage/package.use.build/05_host.use` may be used to
include any host-specific configuration conventionally located in
`/etc/portage/make.conf` whilst `01_package.use.local` can used for build-image
overrides such as hardware- or architecture- specific customisations.

Please note: Certain elements may not work as intended if the overlay-repo
[srcshelton](https://github.com/srcshelton/gentoo-ebuilds) is not available on
the host system performing the container build - any configuration without this
overlay present is largely untested.  This overlay will be automatically
downloaded for non-Gentoo hosts.

**N.B. This build system can be hosted by either `podman` or `docker`, or by
Apple `container` on supported Apple Silicon macOS systems.  Set
`CONTAINER_ENGINE` to `auto`, `container`, `podman`, `docker`, or the full path
of a specific executable.**

If `CONTAINER_ENGINE` is unset or set to `auto` then operational engines are
preferred in the order `container`, `podman`, `docker` on macOS and `podman`,
`docker` on Linux.  A lower-priority engine may be selected by "auto" when it
has a more complete configured Gentoo image pipeline; completeness takes
precedence over the creation timestamps of a partial pipeline.

Minimum supported versions are Apple `container` 1.4.1, Podman 3.4.4 on Linux
(4.0.3 for the host-mounted macOS `podman machine` workflow), and Docker
18.06.0 with client and server API 1.38.  If Podman uses `crun` as its active
OCI runtime, `crun` 1.0.0 or later is also required.

### Apple Container

Use [1.8.0 or later](https://github.com/apple/container/releases/tag/1.8.0)
for security fixes, particularly malformed EXT4 handling, possible memory
disclosure during export, forwarded socket permissions and cluster credentials.
The minimum is **1.4.1**. The latest source-reviewed and runtime-validated
release is **1.8.0**. Lifecycle commands and `--diagnose` distinguish releases
reviewed only in source from newer, unreviewed versions.

Live Apple Silicon checks covered the pinned Gentoo build through `init`,
image discovery, bind mounts, exit status, IPv4 and DNS, manual cleanup and
export/rebuild with preserved environment and provenance. This did not
rebuild the full Portage package set.

Install the full distribution including the build plugins. Plan a service
restart after upgrading when workloads are idle; no reset, kernel replacement
or volume migration is needed.

- [1.6.1](https://github.com/apple/container/releases/tag/1.6.1) fixes signal
  forwarding. Snapshots still use export and rebuild: native commit cannot
  apply our parent environment, entrypoint, command and provenance overrides.
- [1.7.1](https://github.com/apple/container/releases/tag/1.7.1) fixes newer
  BuildKit connections and incomplete build contexts. DNS defaults can be set
  under `[container.dns]` in Apple's `config.toml`. Machine-readable stats
  include `cpuUtilization`. Time Machine excludes image snapshots and container
  filesystems; back up important data separately.
- 1.8.0 enables ordered journaling for newly created named volumes. Its
  [image list](https://github.com/apple/container/pull/2647) can skip unreadable
  images and still succeed. Inventory and prune commands reject these results;
  investigate the reported image before retrying. Container list filters now
  accept `label=KEY` or `label=KEY=VALUE` on 1.8.0 and later.

Startup, builds and snapshots use Apple's `[build]` configuration. The
qualified host used **2 CPUs, 2 GiB, debug off**. The old helper's 4 CPUs
and 8 GiB are no longer forced. For consistent overrides, export
`CONTAINER_BUILDER_CPUS` and `CONTAINER_BUILDER_MEMORY` before **both**
startup and builds. Helper flags `--cpus` and `--memory` apply only to that
invocation. `--start` leaves a running builder alone and reports its actual
settings. Changing resources
or debug settings can recreate the builder, interrupt active builds and
discard its internal cache. This includes the first non-debug build after
upgrading an older, always-debug builder.
Apple's [builder reuse check](https://github.com/apple/container/blob/1.8.0/Sources/ContainerBuild/Builder%2BStart.swift#L92-L138)
also compares the presence of `NO_COLOR` and the value of `BUILDKIT_COLORS`.
We pass both through unchanged to respect output preferences. Keep them
consistent between shells running startup and builds, including automation.

[Builder debug](https://github.com/apple/container/pull/2621) is opt-in in
1.8.0 and exposes **unauthenticated profiling and debug endpoints**. Review
any existing `[build]` setting `debug = true`; these scripts never edit TOML.
Apple combines the flag and TOML setting with logical OR. On 1.8.0 and later,
an explicit opt-out (`CONTAINER_BUILDER_DEBUG=0` or helper `--no-debug`)
therefore rejects conflicting TOML before a build, startup or restart.

Helper `--debug` and `CONTAINER_DEBUG` are for CLI logging only. For intentional
builder debugging, export `CONTAINER_BUILDER_DEBUG=1` consistently, or use
`--builder-debug` for a single helper invocation.

## Continuous integration

The `Validate Gentoo container builds` workflow probes the Docker path on the
native GitHub-hosted amd64 and arm64 Linux runners for relevant pushes and pull
requests.  A monthly schedule and manual dispatch build and validate the full
`gentoo-build` image on both architectures.  Portage binary packages are kept
in generational workflow caches to accelerate later builds.  A restored
generation is mounted read-only as a Portage binary host while the build writes
to a fresh directory.  Only binaries actually selected from the old generation,
plus packages built during the run, enter the next generation; unrelated stale
packages are therefore not carried forward indefinitely.  Manual runs can
independently disable cache restore and cache save: disable both for an isolated
no-binary-package-cache diagnostic run, or disable restore alone to seed a fresh
cache.

Cache keys and optional artifact names contain a generation-affinity label from
`./gentoo-init.docker --print-pkgdir-cache-affinity`.  Its readable portion
identifies Linux, Gentoo architecture, `CHOST`, full profile, compiler family,
and target CPU.  The digest also covers normalized `CPU_FLAGS_ARM` or
`CPU_FLAGS_X86` and the exact compiler and Rust targets.  The complete record is
shown in the workflow summary.  Exact affinity matches select a useful
immutable CI generation; they are deliberately stricter than the safety check
for a long-lived writable package directory.

The writable `PKGDIR` remains organised as architecture, `GENTOO_PKGHOST`, and
profile version.  `GENTOO_PKGHOST` is the sharing boundary: machines using the
same deterministic compiler target can use one value, while heterogeneous
systems can select CPU-class values such as `cortex-a72`.  Its `.metadata`
records architecture, `CHOST`, compiler family, target CPU, and exact default C
and Rust target options.  These are a universal compatibility boundary because
Portage does not compare `CFLAGS` when selecting packages.  Portage separately
verifies USE and dependency compatibility with `--binpkg-respect-use=y` and
`--binpkg-changed-deps=y`; `CPU_FLAGS_*` participate through USE expansion and
therefore belong to CI affinity rather than the metadata rejection boundary.
Legacy metadata containing the same architecture and deterministic CPU is
upgraded in place without removing cached packages.  A genuine mismatch should
use another `GENTOO_PKGHOST`/`PKGDIR`, or move aside only the reported cache
subtree; the shared parent cache need not be deleted.
Deliberate `GENTOO_BUILD_*` experiments remain caller-managed and should use an
isolated `GENTOO_PKGHOST` or disable cache restore and save.

Recognised processors use explicit named compiler targets.  An unknown CPU, or
a virtual CPU whose exposed features do not satisfy its reported model, uses a
deterministic architecture baseline instead.  No image-build fallback uses
`-march=native`, `-mcpu=native`, or Rust `target-cpu=native`; this keeps shared
package directories and distributed compiler workers independent of whichever
machine happens to execute the compiler.

CI preserves the warning for an unknown or feature-masked CPU.  Only after that
warning is detected does it collect `lscpu` and `/proc/cpuinfo` details and, if
needed, download, verify, and build a pinned `cpuid2cpuflags` release.  Known
usable CPUs therefore incur no diagnostic download or compilation cost.

A manual dispatch can also upload one-day compressed image and `PKGDIR`
artifacts.  These are disabled by default because two architectures of images,
and especially the binary-package directories, can exceed the account's
[Actions artifact-storage allowance](https://docs.github.com/en/billing/concepts/product-billing/github-actions#free-use-of-github-actions).

The public `ubuntu-24.04-arm` runner is Linux/arm64, not macOS, so it cannot run
Apple `container`.  GitHub's hosted arm64 macOS runners do not support nested
virtualisation, while Apple `container` runs each container as a lightweight
Linux virtual machine.  Testing that engine therefore requires a bare-metal
self-hosted Apple Silicon runner; the hosted arm64 job exercises the shared
build pipeline through native Docker instead.

Set `VERBOSE` to a non-empty value to report engine selection and every
container-engine command.  Set `TRACE` to a non-empty value to enable shell
execution tracing.

On Linux hosts, ordinary compiler variables such as `CFLAGS`, `CXXFLAGS`, and
`RUSTFLAGS` retain their normal Portage meaning.  The explicit
`GENTOO_BUILD_<FLAG>` form overrides the corresponding value on both Gentoo and
non-Gentoo Linux hosts.  On macOS, ambient compiler variables commonly describe
Apple's compiler rather than the Linux target and are therefore reported and
ignored.  Use `GENTOO_BUILD_<FLAG>` to preserve one deliberate value, or
`GENTOO_USE_HOST_COMPILER_FLAGS=1` to preserve all unprefixed compiler variables.
These deliberate overrides are not incorporated into persistent package-cache
metadata or CI generation affinity; callers using experimental flags should
disable cache reuse or choose a separate `GENTOO_PKGHOST` value for that run.

(If upgrading from a packaged release of `podman` to a more current binary when
the original has already been executed at least once, it may be necessary to
remove the file `/dev/shm/libpod_lock` and then run `podman system renumber`)

## Getting started

In an environment which requires a Linux VM to host containers (e.g. macOS,
etc):

```sh
cp common/local.sh . && cp gentoo-base/etc/portage/make.conf .
eval "${EDITOR} local.sh make.conf"
```

... then use one of the following paths.

- For Apple `container`:

  ```sh
  ./tools/apple-container.sh --start
  CONTAINER_ENGINE=container ./gentoo-init.docker
  ```

  With 1.4.1 or later, `./tools/apple-container.sh --clean` reclaims unused
  space from the root filesystem and writable named volumes of every running
  container. From 1.8.0 Apple also trims these automatically every hour.
  Manual cleanup retries brief contention, then reports failure if still busy.
  It does not delete containers, images or volumes. Startup checks service
  and builder status, not guest connectivity. A destructive `--reset` is not
  a networking remedy.

  To diagnose an **existing running container**, use its name and, optionally,
  a TCP port on which its service should listen:

  ```sh
  ./tools/apple-container.sh --diagnose my-container --port 8080
  ```

  This reports host routes for each attached IPv4 address, host-to-container
  TCP connections, guest exec availability, guest-loopback TCP, guest DNS,
  and host/guest outbound TCP separately.  The service port is the port
  **inside the container**, not a published host port.  A service bound only
  to a specific address may intentionally fail either the loopback or direct
  address check.

  For an HTTP(S) service, optionally test its published host endpoint too:

  ```sh
  ./tools/apple-container.sh --diagnose my-container --port 8080 \
    --published-url http://127.0.0.1:18080/health
  ```

  Supply a health URL served by that container's published port (18080 in
  this example, mapped to container port 8080).  This host `curl` GET must
  complete with a 2xx response within the probe timeout; redirects and other
  HTTP statuses fail.  The response body is discarded without content checks.
  Proxy environment variables and curl configuration files are ignored, and
  HTTPS certificates are verified normally.

  Each command is bounded by `--probe-timeout SECONDS` (default 10; range
  2–300).  The default DNS name is `distfiles.gentoo.org`; the outbound probe
  opens TCP connections to `1.1.1.1:443` independently of DNS.  Override these
  with `--probe-dns NAME --probe-address IPV4 --probe-port PORT` to use
  endpoints appropriate to your network.  Host `jq`, `route`, `ifconfig` and
  `nc` are required; guest probes use `/bin/sh` and Python 3.  Exit codes are 0
  for passed checks, 1 for a failure, and 2 for incomplete checks without a
  failure.  Nothing is installed, restarted, or reconfigured.  On timeout the
  local probe process is killed; guest Python probes also have their own
  deadlines.  Name resolution uses the guest resolver, including hosts files
  and caches; success does not necessarily mean that a new DNS query reached a
  server.

  [Upstream issue #1881](https://github.com/apple/container/issues/1881)
  describes VPN-related host routing and guest outbound failures.  A
  [report using 1.4.1](https://github.com/apple/container/issues/1881#issuecomment-5748086051)
  also describes a stale tunnel despite Tailscale reporting itself stopped,
  and failures persisting after the host route was corrected.

  [1.5.0 fixes egress loss after localhost DNS changes](https://github.com/apple/container/pull/2256)
  by updating only Container's PF anchor instead of reloading the host's entire
  ruleset.  That fix addresses a specific DNS-management failure, not all
  VPN-related failures described above; the diagnostic and recovery guidance
  remains applicable. Check routes, DNS and VPN policy before considering
  a disruptive restart. The helper does not change DNS or VPN settings.

  A [further 1.4.1 report](https://github.com/apple/container/issues/1881#issuecomment-5749912618)
  found that connecting NordVPN broke published-port access and guest internet
  access even with correct host routing and working guest loopback.  In that
  setup, Azure VPN alone worked, and disconnecting NordVPN immediately restored
  connectivity without a restart.  These are reported observations, not a
  confirmed diagnosis of the underlying cause or a claim that all VPNs fail.

- For `podman` or Podman Desktop:

  ```sh
  ./tools/podman-machine-setup.sh --init
  ```

- For Docker, start Docker Desktop and run:

  ```sh
  CONTAINER_ENGINE=docker ./gentoo-init.docker
  ```

- On a host running a non-Gentoo Linux distribution:

  ```sh
  cp common/local.sh . && eval "${EDITOR} local.sh"
  ./tools/host-init.sh
  sudo ./gentoo-init.docker
  ```

- On Gentoo Linux:

  ```sh
  eval "${EDITOR} common/local.sh"
  sudo ./tools/sync-portage.sh
  sudo dispatch-conf
  sudo ./gentoo-init.docker
  ```

## Container Images

- `gentoo-env`

   Empty stage with global environment variables set;

- `gentoo-stage3`

   Latest Gentoo `stage3` image, copied on top of `env` image to preserve
   environment;

- `gentoo-init`

   `gentoo-stage3`, with additional filesystem setup and entrypoint which will
   install `@system` to a separate build-root when the container is invoked;

- `gentoo-base`

   Intermediate `stage3` with with a new `@system` installed to a dedicated
   build-root, committed by running `gentoo-init` rather than built from a
   Containerfile file;

- `gentoo-build`

   `@system` deployment relocated to the container root, ready to be used as
   the build environment to create new binary packages.

<!-- vi: set colorcolumn=80: -->
