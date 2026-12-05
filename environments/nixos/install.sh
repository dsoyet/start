#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_dir/common.sh"

system=$(host_system) || exit $?
printf 'Host: %s, uid=%s\n' "$system" "$EUID"
if [[ -r /etc/os-release ]]; then
  (source /etc/os-release; printf 'Distribution: %s\n' "${PRETTY_NAME:-unknown}")
fi

admin=()
can_admin=0
if (( EUID == 0 )); then
  can_admin=1
elif command -v sudo >/dev/null && sudo -n true; then
  admin=(sudo -n)
  can_admin=1
fi

if (( ! can_admin )) && command -v docker >/dev/null &&
  [[ -S /var/run/docker.sock ]]; then
  if [[ -x ${NIX_BUILDER_BIN_DIR:-$HOME/.local/bin}/nixos-builder-container ]] || ! find_nix; then
    printf 'Using the local Docker engine for user-level Nix provisioning.\n'
    exec bash "$script_dir/container.sh" install
  fi
fi

sandbox_mode=${NIX_BUILDER_SANDBOX:-auto}
with_qemu=${NIX_BUILDER_INSTALL_QEMU:-1}
[[ $sandbox_mode == auto || $sandbox_mode == true || $sandbox_mode == false ]] ||
  die 'NIX_BUILDER_SANDBOX must be auto, true or false.'
[[ $with_qemu == 0 || $with_qemu == 1 ]] || die 'NIX_BUILDER_INSTALL_QEMU must be 0 or 1.'

case "$system" in
  x86_64-linux)
    qemu_binary=qemu-system-x86_64
    apt_qemu=(qemu-system-x86 ovmf)
    dnf_qemu=(qemu-system-x86-core edk2-ovmf)
    ;;
  aarch64-linux)
    qemu_binary=qemu-system-aarch64
    apt_qemu=(qemu-system-arm qemu-efi-aarch64)
    dnf_qemu=(qemu-system-aarch64-core edk2-aarch64)
    ;;
esac

host_tools=(curl git xz unshare zstd python3)
apt_packages=(ca-certificates curl git xz-utils util-linux zstd python3 time)
dnf_packages=(ca-certificates curl git xz util-linux zstd python3 time)
if (( with_qemu )); then
  host_tools+=("$qemu_binary" qemu-img)
  apt_packages+=(qemu-utils "${apt_qemu[@]}")
  dnf_packages+=(qemu-img "${dnf_qemu[@]}")
fi

missing=()
for tool in "${host_tools[@]}"; do
  command -v "$tool" >/dev/null || missing+=("$tool")
done
if (( with_qemu )) && ! command -v dpkg-query >/dev/null && ! command -v rpm >/dev/null; then
  printf 'Firmware will be discovered during verification.\n'
elif (( with_qemu )) && command -v apt-get >/dev/null &&
  ! dpkg-query -W -f='${db:Status-Status}\n' "${apt_qemu[1]}" 2>/dev/null | grep -qx installed; then
  missing+=("${apt_qemu[1]}")
elif (( with_qemu )) && command -v dnf >/dev/null && ! rpm -q "${dnf_qemu[1]}" >/dev/null; then
  missing+=("${dnf_qemu[1]}")
fi

# The distro package provides a supported root installation on Debian-like
# runners without systemd. Root tasks can use its local store in that case.
if ! find_nix && (( EUID == 0 )) && ! systemd_active; then
  command -v apt-get >/dev/null ||
    die 'A non-systemd root runner requires a preinstalled Nix or a Debian-compatible nix-bin package.'
  apt_packages+=(nix-bin)
  missing+=(nix-bin)
fi

if (( ${#missing[@]} )); then
  (( can_admin )) || die "Missing host tools (${missing[*]}); uid=$EUID has no passwordless sudo."
  if command -v apt-get >/dev/null; then
    "${admin[@]}" apt-get update
    "${admin[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${apt_packages[@]}"
    "${admin[@]}" apt-get clean
  elif command -v dnf >/dev/null; then
    "${admin[@]}" dnf -y install "${dnf_packages[@]}"
    "${admin[@]}" dnf clean packages
  else
    die 'Install the listed host tools using the distribution package manager, then rerun.'
  fi
fi

if ! find_nix; then
  installer=$(mktemp)
  trap 'rm -f -- "$installer"' EXIT
  curl --fail --silent --show-error --location --retry 3 https://nixos.org/nix/install --output "$installer"
  if systemd_active && (( can_admin )); then
    sh "$installer" --daemon --yes
  elif (( EUID != 0 )); then
    if [[ ! -d /nix ]] && (( can_admin )); then
      "${admin[@]}" install -d -m 0755 -o "$(id -u)" -g "$(id -g)" /nix
    fi
    [[ -w /nix ]] || die 'Single-user Nix requires a writable /nix directory.'
    sh "$installer" --no-daemon --yes
  else
    die 'Nix installation requires a supported package or a systemd daemon.'
  fi
  find_nix || die 'Nix was installed but its executable could not be found.'
fi

if systemd_active && (( can_admin )) &&
  systemctl list-unit-files nix-daemon.socket --no-legend | grep -q '^nix-daemon.socket'; then
  "${admin[@]}" systemctl enable --now nix-daemon.socket
fi

if [[ $sandbox_mode == auto ]]; then
  if [[ -S /nix/var/nix/daemon-socket/socket ]] && (( can_admin )); then
    if "${admin[@]}" unshare --mount --pid --fork true 2>/dev/null; then sandbox_mode=true; else sandbox_mode=false; fi
  elif unshare --map-root-user --mount --pid --fork true 2>/dev/null; then
    sandbox_mode=true
  else
    sandbox_mode=false
  fi
fi

if [[ $sandbox_mode == false ]]; then
  printf 'WARNING: Nix build sandbox is disabled. Only build trusted sources in this environment.\n' >&2
fi

settings=$(mktemp)
trap 'rm -f -- "$settings" "${installer:-}"' EXIT
cat >"$settings" <<EOF
extra-experimental-features = nix-command flakes
substituters = https://cache.nixos.org/
require-sigs = true
sandbox = $sandbox_mode
EOF

if (( can_admin )); then
  config_dir=/etc/nix
  config_command=("${admin[@]}")
else
  config_root=${XDG_CONFIG_HOME:-$HOME/.config}
  [[ $config_root == /* ]] || config_root=$HOME/.config
  config_dir=$config_root/nix
  config_command=()
fi

"${config_command[@]}" install -d -m 0755 "$config_dir"
"${config_command[@]}" install -m 0644 "$settings" "$config_dir/nixos-builder.conf"
include='!include nixos-builder.conf'
if ! grep -Fxq "$include" "$config_dir/nix.conf" 2>/dev/null; then
  printf '\n%s\n' "$include" | "${config_command[@]}" tee -a "$config_dir/nix.conf" >/dev/null
fi

if (( can_admin )); then
  nix_bin=$(dirname -- "$(command -v nix)")
  case "$nix_bin" in
    /nix/var/nix/profiles/default/bin)
      # /usr/local/bin is on PATH for non-login Cloud Task shells.
      "${admin[@]}" install -d -m 0755 /usr/local/bin
      if [[ ! -e /usr/local/bin/nix && ! -L /usr/local/bin/nix ]]; then
        "${admin[@]}" ln -s "$nix_bin/nix" /usr/local/bin/nix
      fi
      ;;
  esac
  if systemd_active && systemctl is-active --quiet nix-daemon.service; then
    "${admin[@]}" systemctl restart nix-daemon.service
  fi
fi

nix --version
nix flake metadata --help >/dev/null
nix store ping
printf 'Nix is available. Effective client sandbox setting: '
nix config show sandbox 2>/dev/null || nix show-config | grep '^sandbox = '
