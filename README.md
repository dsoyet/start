# Codex Cloud Bootstrap

Phase 1 prepares Linux Codex Cloud VMs to evaluate and build NixOS flakes. The included smoke flake exercises a locally built package, a NixOS system closure, and a bootable UEFI RAW image.

## Create the NixOS Builder environment

In Codex, choose **Work in → Cloud → Create environment**. Connect `dsoyet/start` on `main`, name the environment **NixOS Builder**, and keep access private if it is for your own tasks. Select **Package managers** and allow the additional domains listed below. In the managed Cloud VM with a read-only home directory, configure these environment variables:

```dotenv
NIX_BUILDER_BIN_DIR=/workspace/.nixos-builder/bin
NIX_BUILDER_CACHE_DIR=/workspace/.nixos-builder/cache
NIX=/workspace/.nixos-builder/bin/nix
```

Cloud reserves `PATH` in the environment editor. In the **Start skill**, tell tasks to use `"$NIX"` directly or start their shell block with `export PATH="$NIX_BUILDER_BIN_DIR:$PATH"`. Use this as the Environment **Install script**, with the working directory set to the repository checkout.

```bash
set -e
if [ ! -f environments/nixos/install.sh ]; then cd start; fi
bash environments/nixos/install.sh
bash environments/nixos/verify.sh --quick
```

Publish after setup passes. A new task started from the published environment inherits the prepared filesystem. Native installation enables the systemd daemon socket for the next VM startup. The Docker path saves its launcher and base-image cache so a fresh Docker Engine can load the prepared image locally. The Docker volume retains the Nix Store across invocations on the same engine. Keep disk image construction in a fresh task so the published snapshot does not need to carry a test disk. [Codex Cloud environment guide](https://learn.chatgpt.com/docs/environments/cloud-environments)

## Verify in a fresh task

From the repository checkout, run a complete verification, including the QEMU boot and guest serial marker.

```bash
bash environments/nixos/verify.sh --require-boot
```

The default verification runs the same stages and reports QEMU as skipped if its prerequisites are absent. Use `--quick` for the binary cache, local package build and NixOS evaluation, or `--no-boot` to build the image without starting QEMU. The smoke test prints elapsed time, free store space before and after, and the RAW image's logical and allocated size. A failed required stage returns a nonzero exit code. KVM and namespace probes report the specific OS error when unavailable.

Other NixOS repositories can be made available to the task through the environment's repository picker or an authorized checkout. From that repository, a typical Cloud system build is:

```bash
"$NIX" build "path:$PWD#nixosConfigurations.HOST.config.system.build.toplevel" --no-link
```

## Host and image requirements

- Linux on `x86_64` or `aarch64`. The installer can provision host tools via APT or DNF. An unprivileged, non-systemd host needs a writable `/nix` for the official single-user installation. A Debian-compatible root runner without systemd uses distribution Nix and its local store. A supported systemd host uses the official multi-user installer and build users.
- On an unprivileged VM with the Cloud local Docker socket and no native Nix, setup prepares the official `nixos/nix:2.36.0` image and installs a `nix` launcher. The default launcher location is `~/.local/bin`, and the image archive uses `$XDG_CACHE_HOME/nixos-builder`, defaulting to `~/.cache/nixos-builder`. The container uses the engine's managed network, a dedicated Nix Store volume, and the host CA bundle read-only. TLS and Nix cache signature checks remain active. It builds with Docker isolation and the inner Nix sandbox disabled. Build trusted flakes only. If a Git-backed flake mount is rejected by Git ownership checks, use a `path:` flake reference for the mounted checkout. Store paths in Docker mode are container-local. To inspect a result directly, run `nixos-builder-container run` with a command that reads the store path.
- The installer probes namespaces and keeps the sandbox enabled when the probe succeeds. Use `NIX_BUILDER_SANDBOX=true` to require it or `NIX_BUILDER_SANDBOX=false` for a restricted dedicated VM that will run trusted builds. Actual build and image results are reported separately. `NIX_BUILDER_INSTALL_QEMU=0` skips optional host emulation packages. [Nix installation modes](https://nix.dev/manual/nix/2.36/installation/)
- The included UEFI smoke image uses the upstream `raw-efi` builder with its `kvm` build feature requirement removed for this target. The pinned upstream QEMU command supports falling back to TCG, and the subsequent boot check explicitly chooses KVM or TCG based on the `/dev/kvm` probe. Other flakes may still require a KVM-enabled build machine. [NixOS image builders](https://nixos.org/manual/nixos/stable/#sec-building-image) · [Pinned QEMU acceleration selection](https://github.com/NixOS/nixpkgs/blob/dd3cfcafd3168dacca0c76edcb40f60247041ade/nixos/lib/qemu-common.nix)
- Use a **32 GiB** Cloud VM for the complete run where your plan provides it. Closure size depends on the target. Image commands default to no result symlinks, Nix builds use the official binary cache, and the scripts do not garbage-collect other work. [Codex Cloud VM specifications](https://learn.chatgpt.com/docs/environments/cloud-environments#vm-specifications)

## Network access

| Destination | Use |
| --- | --- |
| `github.com`, `api.github.com`, `codeload.github.com` | Repository checkout and pinned GitHub flake source |
| `nixos.org`, `releases.nixos.org` | Official scripted installer and binary tarball |
| `cache.nixos.org` | Store metadata and signed binary substitutes |
| `registry-1.docker.io`, `auth.docker.io` and Docker Hub's layer download hosts | Official Nix image for VMs using the Docker path. The default Cloud Docker daemon reached Docker Hub in the observed run. |
| `archive.ubuntu.com`, `security.ubuntu.com`, `deb.debian.org`, `security.debian.org` | Normal APT mirrors. Use the actual hosts listed by your VM's APT sources. |
| DNF mirrors configured by the VM | Host tools on Fedora-family systems |
| Additional source hosts referenced by your own flake | Dependencies that are unavailable from the Nix binary cache |

## Verification status

### Hosted Linux reference run

[GitHub Actions run 47537442501](https://github.com/dsoyet/start/actions/runs/47537442501) passed on Ubuntu 24.04 with Nix 2.36.0 and 4 CPUs. It ran setup twice and confirmed that a new login shell could access Nix. The full verification took 161 seconds and used 5,994,712 KiB of additional filesystem space. The NixOS system build took 19 seconds, RAW construction took 84 seconds, and QEMU TCG boot took 49 seconds. The image was 4,664,066,048 bytes logically and occupied 2,221,004 KiB. The VM printed `NIXOS_BUILDER_BOOT_OK`. The unprivileged namespace and KVM probes were unavailable on this runner.

### Codex Cloud initial provisioning check

The private Cloud setup draft was exercised on 2026-12-05 at commit [`4cc978d`](https://github.com/dsoyet/start/commit/4cc978d60d2b4897e6d692838c3144acf028bac7). The VM reported Debian 13, x86-64, 5 online CPUs, a 32 GiB cgroup memory limit, and 62,629,340 KiB free on the workspace filesystem both before and after the run.

| Check | Observed result |
| --- | --- |
| Cloud repository checkout, Bash syntax, installer and cache HTTPS endpoints | Pass. The requested checkout matched `main`. The endpoints responded after adding the explicit allowlist. |
| Install script and repeat attempt | Fail in 0.029 s and 0.020 s. The task ran as UID 1000 without `sudo` or the required host tools. Repeat success and persistence remain unverified. |
| Namespace probe in task command sandbox | Failed with `/proc/self/uid_map: Read-only file system`. |
| KVM | Unavailable. `/dev/kvm` was absent. |
| Nix package, NixOS evaluation and system, RAW build, QEMU boot | Unverified. Nix was unavailable, so these stages were never reached. RAW size and successful-build resource usage are unavailable. |

### Codex Cloud Docker validation

On 2026-12-06 (Asia/Shanghai), commit [`187e2eb`](https://github.com/dsoyet/start/commit/187e2ebb39b3bd5347c143451918cdab386b97aa) installed the workspace launcher and passed `verify.sh --require-boot` on the selected Cloud VM. A new non-login shell with the workspace bin on its path resolved Nix 2.36.0. The official Docker image and the dedicated Nix Store volume were reused. Checks passed for the signed binary cache, a local probe package, NixOS evaluation, the system closure, RAW construction, and the QEMU serial boot marker. The VM had no `/dev/kvm`, and the test used TCG.

The warm verification took **83 seconds** including **19 seconds** for the RAW stage and **56 seconds** for boot. The image occupied **2,221,096 KiB** and had a logical size of **4,664,066,048 bytes**. Workspace free space was 44,320,856 KiB before this run and 44,319,424 KiB after it. The cached Docker image archive was 617,857,536 bytes. A separate run using the same managed Docker network also built the RAW output and verified the cached probe without network access. The Docker container's user namespace probe was blocked. These are setup-task results. Reuse from a fresh task is tracked separately.

### Published environment and fresh Cloud task

The private **NixOS Builder** Cloud environment was published on 2026-12-06 (Asia/Shanghai). A separate task inherited the launcher, the 617,857,536-byte base-image archive, the loaded image, and the named Nix Store volume before its first Nix invocation. It did not call the setup script or reinstall Nix.

| Fresh-task check | Exit code | Wall time |
| --- | ---: | ---: |
| `"$NIX" --version` reported Nix 2.36.0 | 0 | 8.181 s |
| Offline build of the pinned smoke package | 0 | 22.846 s |
| External `github:NixOS/nixpkgs` flake build of `hello` at the pinned revision | 0 | 71.273 s |

These results cover x86-64 and software-emulated QEMU. AArch64 and hardware-accelerated KVM were not exercised. The fresh task fetched the external flake through Nix. The user-facing repository selection can attach other authorized repositories to this environment.
