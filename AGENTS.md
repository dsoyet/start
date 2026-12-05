# Codex Cloud Bootstrap

This repository bootstraps Codex Cloud build environments. Keep production configurations, deployment scripts, and credentials in separate repositories or their original systems.

- Keep NixOS environment scripts under `environments/nixos/` and the standalone test flake under `environments/nixos/smoke-test/`.
- Keep Linux shell scripts in Bash with LF line endings. Validate changes with `bash -n`, then exercise installation and verification on a Linux Cloud task. Record the task type, measured results, and skipped tests in the README.
- Pin the smoke flake in `flake.lock`. Refresh it deliberately and verify the system configuration and image after a dependency update.
- Use the standard Nix store, system configuration under `/etc/nix`, the user's XDG configuration path when applicable, and the system temporary directory. Respect explicit configuration and use the Nix distribution's own profile layout.
- Keep build outputs, Nix Store data, caches, credentials, and project-level `.gitconfig` files out of Git. Do not run garbage collection automatically on a shared or published environment.
- For Git commands through Codex, set `GIT_CONFIG_GLOBAL` to the current Codex Project root's absolute `.gitconfig` path and set `GIT_CONFIG_NOSYSTEM=1` in the same shell. The Codex Project root is independent of individual repository checkouts. Stop Git writes if the root or its config is missing, or if effective author or committer identity conflicts with that config. Repository-local remotes and tracking settings may still be used.
