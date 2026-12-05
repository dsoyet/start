#!/usr/bin/env bash
set -uo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_dir/common.sh"

container_launcher=${NIX_BUILDER_BIN_DIR:-$HOME/.local/bin}/nixos-builder-container
if [[ ${NIXOS_BUILDER_INSIDE_CONTAINER:-0} != 1 && -x $container_launcher ]]; then
  exec "$container_launcher" verify "$script_dir" "$@"
fi

usage() {
  printf 'Usage: %s [--quick] [--require-boot] [--no-boot]\n' "${0##*/}"
}

quick=0
boot=auto
while (( $# )); do
  case "$1" in
    --quick) quick=1 ;;
    --require-boot) boot=required ;;
    --no-boot) boot=off ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "Unknown argument: $1" ;;
  esac
  shift
done
[[ $boot != required || $quick == 0 ]] || die '--require-boot requires a full run.'

system=$(host_system) || exit $?
work=$(mktemp -d) || die 'Cannot allocate a temporary directory.'
trap 'rm -rf -- "$work"' EXIT
flake="path:$script_dir/smoke-test"
failures=0

report() {
  local status=$1 label=$2 detail=$3
  printf '[%s] %s — %s\n' "$status" "$label" "$detail"
  if [[ $status == FAIL ]]; then
    failures=$((failures + 1))
  fi
}

run() {
  local label=$1
  shift
  local rc elapsed started=$SECONDS
  if "$@" >"$work/step.log" 2>&1; then
    elapsed=$((SECONDS - started))
    report PASS "$label" "${elapsed}s"
  else
    rc=$?
    elapsed=$((SECONDS - started))
    report FAIL "$label" "exit $rc after ${elapsed}s"
    tail -n 35 "$work/step.log" >&2
    return "$rc"
  fi
}

root_available_kib() {
  local store=/nix
  [[ -d $store ]] || store=/
  df -Pk "$store" | awk 'NR == 2 {print $4}'
}

print_summary() {
  local after
  after=$(root_available_kib)
  printf 'Resource usage: wall_seconds=%s store_free_before_kib=%s store_free_after_kib=%s store_delta_kib=%s\n' \
    "$((SECONDS - started))" "$before" "$after" "$((before - after))"
  printf 'Verification failures: %s\n' "$failures"
}

settings() {
  nix config show 2>/dev/null || nix show-config
}

verify_cache() {
  curl --fail --silent --show-error --location --max-time 30 https://cache.nixos.org/nix-cache-info
  local path
  path=$(nix eval --no-write-lock-file --raw "$flake#packages.$system.cached.outPath") || return
  nix path-info --store https://cache.nixos.org/ "$path"
}

verify_system_eval() {
  local platform
  platform=$(nix eval --no-write-lock-file --raw "$flake#nixosConfigurations.$system.config.nixpkgs.hostPlatform.system") || return
  [[ $platform == "$system" ]] && nix eval --no-write-lock-file --raw "$flake#nixosConfigurations.$system.config.system.build.toplevel.drvPath"
}

verify_probe() {
  local out
  out=$(nix build --no-write-lock-file --no-link --print-out-paths "$flake#packages.$system.probe") || return
  grep -Fxq NIXOS_BUILDER_PACKAGE_OK "$out/result"
}

verify_image() {
  local output
  output=$(nix build --no-write-lock-file --no-link --print-out-paths "$flake#packages.$system.image") || return
  local image="$output/nixos-builder-smoke.img"
  [[ -s $image ]] || { printf 'Missing expected RAW file: %s\n' "$image"; return 1; }
  printf 'RAW logical bytes: %s\n' "$(stat -c %s "$image")"
  printf 'RAW allocated KiB: %s\n' "$(du -k "$image" | cut -f1)"
  if command -v qemu-img >/dev/null; then qemu-img info -f raw "$image" || return; fi
  printf '%s\n' "$output" >"$work/image-output"
}

find_firmware() {
  local base
  base=$(dirname -- "$(command -v "$qemu")")
  firmware="$base/nixos-builder-firmware"
  variables="$base/nixos-builder-variables"
  [[ -r $firmware && -r $variables ]] && return 0
  case "$system" in
    x86_64-linux)
      for base in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd /usr/share/edk2/ovmf/OVMF_CODE.fd; do
        firmware=$base
        variables=${base/CODE/VARS}
        [[ -r $firmware && -r $variables ]] && return 0
      done
      ;;
    aarch64-linux)
      for base in /usr/share/AAVMF/AAVMF_CODE.fd /usr/share/edk2/aarch64/QEMU_EFI-pflash.raw; do
        firmware=$base
        case "$base" in
          */AAVMF_CODE.fd) variables=${base/CODE/VARS} ;;
          *) variables=${base%/*}/vars-template-pflash.raw ;;
        esac
        [[ -r $firmware && -r $variables ]] && return 0
      done
      ;;
  esac
  return 1
}

verify_boot() {
  local output image qemu_cpu qemu_machine accel
  output=$(cat "$work/image-output") || return
  image="$output/nixos-builder-smoke.img"
  accel=tcg
  if kvm_api >/dev/null 2>&1; then accel=kvm; fi
  case "$system" in
    x86_64-linux) qemu_machine=q35; qemu_cpu=max ;;
    aarch64-linux) qemu_machine=virt; qemu_cpu=cortex-a72 ;;
  esac
  if [[ $accel == kvm ]]; then qemu_cpu=host; fi
  cp -- "$variables" "$work/efi-vars.fd" || return
  printf 'QEMU acceleration: %s\n' "$accel" >"$work/boot.log"
  timeout "${NIX_BUILDER_BOOT_TIMEOUT:-240}" "$qemu" \
    -machine "$qemu_machine,accel=$accel" -cpu "$qemu_cpu" -m 1536 -smp 2 \
    -display none -monitor none -serial stdio -nic none -no-reboot \
    -drive "if=pflash,format=raw,readonly=on,file=$firmware" \
    -drive "if=pflash,format=raw,file=$work/efi-vars.fd" \
    -drive "if=virtio,format=raw,snapshot=on,file=$image" >>"$work/boot.log" 2>&1
  local rc=$?
  if (( rc != 0 )) || ! grep -Fq NIXOS_BUILDER_BOOT_OK "$work/boot.log"; then
    printf 'QEMU exit: %s; expected NixOS boot marker required.\n' "$rc"
    tail -n 45 "$work/boot.log"
    return 1
  fi
  grep -E 'QEMU acceleration:|NIXOS_BUILDER_BOOT_OK' "$work/boot.log"
}

started=$SECONDS
before=$(root_available_kib)
cpus=$(getconf _NPROCESSORS_ONLN 2>/dev/null || nproc)
printf 'Host: %s, uid=%s, CPUs=%s\n' "$system" "$EUID" "$cpus"
awk '/^(MemTotal|MemAvailable):/ {print}' /proc/meminfo
df -hP / "$work"
[[ ! -d /nix ]] || df -hP /nix
if [[ -r /sys/fs/cgroup/memory.max ]]; then
  printf 'Cgroup memory.max: %s\n' "$(cat /sys/fs/cgroup/memory.max)"
fi

if ns_error=$(unshare --map-root-user --mount --pid --fork true 2>&1); then
  report PASS 'User/mount/PID namespace probe' 'unshare works for the current user'
else
  report SKIP 'User/mount/PID namespace probe' "$ns_error"
fi
if kvm_detail=$(kvm_api 2>&1); then
  report PASS 'KVM API' "$kvm_detail"
else
  report SKIP 'KVM API' "$kvm_detail; software QEMU can still be tested"
fi

if ! find_nix; then
  report FAIL 'Nix' 'not found; run install.sh in the environment setup'
  for stage in 'Official binary cache through Nix' 'Local Nix package build' 'NixOS system evaluation' \
    'NixOS system build' 'RAW image build' 'QEMU boot'; do
    report SKIP "$stage" 'Nix is unavailable'
  done
  print_summary
  exit 1
fi

if run 'Nix store and flakes' bash -c 'nix --version && nix flake metadata --help >/dev/null && nix store ping'; then
  cat "$work/step.log"
fi
if config=$(settings); then
  printf '%s\n' "$config" | grep -E '^(sandbox|build-users-group|system-features|substituters|experimental-features) = '
else
  report FAIL 'Nix configuration' 'cannot read effective client settings'
fi

run 'Official binary cache and cached package path' verify_cache || true
run 'Local Nix package build' verify_probe || true
system_evaluated=0
if run 'NixOS system evaluation' verify_system_eval; then system_evaluated=1; fi

if (( quick )); then
  report SKIP 'NixOS system build' '--quick requested'
  report SKIP 'RAW image build' '--quick requested'
  report SKIP 'QEMU boot' '--quick requested'
else
  if (( system_evaluated )); then
    run 'NixOS system build' nix build --no-write-lock-file --no-link "$flake#nixosConfigurations.$system.config.system.build.toplevel" || true
    if run 'RAW image build' verify_image; then
      cat "$work/step.log"
    fi
  else
    report SKIP 'NixOS system build' 'system evaluation failed'
    report SKIP 'RAW image build' 'system evaluation failed'
  fi
  qemu=qemu-system-${system%-linux}
  if [[ $boot == off ]]; then
    report SKIP 'QEMU boot' '--no-boot requested'
  elif [[ ! -s $work/image-output ]] || ! command -v "$qemu" >/dev/null || ! find_firmware; then
    boot_status=SKIP
    [[ $boot != required ]] || boot_status=FAIL
    report "$boot_status" 'QEMU boot' 'a built RAW image, QEMU and matching UEFI firmware are required'
  elif run 'QEMU boot' verify_boot; then
    cat "$work/step.log"
  fi
fi

print_summary
(( failures == 0 ))
