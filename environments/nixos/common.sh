#!/usr/bin/env bash

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

host_system() {
  [[ $(uname -s) == Linux ]] || die 'This environment requires Linux.'
  case "$(uname -m)" in
    x86_64) printf '%s\n' x86_64-linux ;;
    aarch64) printf '%s\n' aarch64-linux ;;
    *) die "Unsupported architecture: $(uname -m)" ;;
  esac
}

find_nix() {
  local bin
  if command -v nix >/dev/null; then
    return 0
  fi
  for bin in /nix/var/nix/profiles/default/bin "$HOME/.nix-profile/bin" "${XDG_STATE_HOME:-$HOME/.local/state}/nix/profile/bin"; do
    if [[ -x "$bin/nix" ]]; then
      export PATH="$bin:$PATH"
      return 0
    fi
  done
  return 1
}

systemd_active() {
  [[ -d /run/systemd/system ]] && command -v systemctl >/dev/null
}

kvm_api() {
  python3 - <<'PY'
import fcntl
import os
import sys

try:
    fd = os.open("/dev/kvm", os.O_RDWR)
    try:
        version = fcntl.ioctl(fd, 0xAE00, 0)
    finally:
        os.close(fd)
except OSError as error:
    print(f"{error.strerror}: /dev/kvm")
    sys.exit(1)

print(f"/dev/kvm API version {version}")
sys.exit(version != 12)
PY
}
