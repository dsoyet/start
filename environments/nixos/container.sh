#!/usr/bin/env bash
set -euo pipefail

# The Cloud VM exposes a local Docker engine. The Nix store belongs to the
# container, so no host /nix, host packages or privileged container is required.
image=nixos/nix:2.36.0
local_image=nixos-builder-base:2.36.0
store_volume=nixos-builder-store-2-36
cache_root=${XDG_CACHE_HOME:-$HOME/.cache}
[[ $cache_root == /* ]] || cache_root=$HOME/.cache
image_archive="$cache_root/nixos-builder/nix-2.36.0.tar"

docker_local() {
  env -u DOCKER_HOST -u DOCKER_CONTEXT -u DOCKER_TLS -u DOCKER_TLS_VERIFY -u DOCKER_CERT_PATH \
    docker --host=unix:///var/run/docker.sock "$@"
}

restore_image() {
  if ! docker_local image inspect "$local_image" >/dev/null 2>&1; then
    if [[ ! -s $image_archive ]]; then
      printf 'Nix container is not prepared. Run environments/nixos/install.sh.\n' >&2
      return 1
    fi
    docker_local image load --input "$image_archive" >&2
  fi
}

prepare_image() {
  if [[ -s $image_archive ]]; then
    restore_image
    return
  fi
  if ! docker_local image inspect "$image" >/dev/null 2>&1; then
    docker_local pull "$image"
  fi
  docker_local tag "$image" "$local_image"
  mkdir -p "$(dirname -- "$image_archive")"
  local temporary
  temporary=$(mktemp "${image_archive}.XXXXXXXX")
  if docker_local image save --output "$temporary" "$local_image"; then
    mv -f -- "$temporary" "$image_archive"
  else
    rm -f -- "$temporary"
    return 1
  fi
}

run_in_container() {
  local workdir=$1 access=$2
  shift 2
  local mount_args=(--mount "type=bind,source=$workdir,target=$workdir$access")
  local ca="${NIX_SSL_CERT_FILE:-${SSL_CERT_FILE:-/etc/ssl/certs/ca-certificates.crt}}"
  if [[ -r $ca ]]; then
    mount_args+=(--mount "type=bind,source=$(readlink -f -- "$ca"),target=/tmp/nixos-builder-ca.crt,readonly")
    mount_args+=(-e NIX_SSL_CERT_FILE=/tmp/nixos-builder-ca.crt -e SSL_CERT_FILE=/tmp/nixos-builder-ca.crt)
    mount_args+=(-e CURL_CA_BUNDLE=/tmp/nixos-builder-ca.crt -e GIT_SSL_CAINFO=/tmp/nixos-builder-ca.crt)
  fi
  local config
  config=$(cat <<'EOF'
experimental-features = nix-command flakes
substituters = https://cache.nixos.org/
require-sigs = true
sandbox = false
EOF
)
  restore_image
  docker_local run --rm --pull=never \
    --mount "type=volume,source=$store_volume,target=/nix" \
    "${mount_args[@]}" --workdir "$workdir" \
    -e NIXOS_BUILDER_INSIDE_CONTAINER=1 -e "NIX_CONFIG=$config" \
    -e HTTP_PROXY -e HTTPS_PROXY -e NO_PROXY -e http_proxy -e https_proxy -e no_proxy \
    --entrypoint /bin/sh "$local_image" -c 'exec "$@"' nixos-builder "$@"
}

case "${1:-}" in
  install)
    prepare_image
    run_in_container "$(pwd -P)" ',readonly' nix --version
    user_bin=$HOME/.local/bin
    mkdir -p "$user_bin"
    if [[ -e $user_bin/nix ]] && ! grep -q '^# nixos-builder container launcher$' "$user_bin/nix"; then
      printf 'Refusing to replace existing executable %s\n' "$user_bin/nix" >&2
      exit 1
    fi
    if [[ $(realpath -- "${BASH_SOURCE[0]}") != "$user_bin/nixos-builder-container" ]]; then
      install -m 0755 "${BASH_SOURCE[0]}" "$user_bin/nixos-builder-container"
    fi
    cat >"$user_bin/nix" <<'EOF'
#!/usr/bin/env bash
# nixos-builder container launcher
exec "$HOME/.local/bin/nixos-builder-container" run nix "$@"
EOF
    chmod 0755 "$user_bin/nix"
    for profile in "$HOME/.profile" "$HOME/.bashrc"; do
      marker='# nixos-builder: standard user executable directory'
      if ! grep -Fxq "$marker" "$profile" 2>/dev/null; then
        cat >>"$profile" <<'EOF'

# nixos-builder: standard user executable directory
case ":$PATH:" in
  *":$HOME/.local/bin:"*) ;;
  *) export PATH="$HOME/.local/bin:$PATH" ;;
esac
EOF
      fi
    done
    ;;
  run)
    shift
    run_in_container "$(pwd -P)" '' "$@"
    ;;
  verify)
    dir=$2
    shift 2
    run_in_container "$dir" ',readonly' nix shell --no-write-lock-file \
      "path:$dir/smoke-test#verificationTools" -c bash "$dir/verify.sh" "$@"
    ;;
  *)
    printf 'Usage: %s {install|run COMMAND...|verify DIRECTORY [OPTIONS...]}\n' "${0##*/}" >&2
    exit 2
    ;;
esac
