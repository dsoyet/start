{
  description = "NixOS Builder smoke test";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

  outputs =
    { self, nixpkgs, ... }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forSystems = nixpkgs.lib.genAttrs systems;
    in
    {
      nixosConfigurations = forSystems (
        system:
        nixpkgs.lib.nixosSystem {
          modules = [
            { nixpkgs.hostPlatform = system; }
            ./system.nix
          ];
        }
      );

      packages = forSystems (
        system:
        let
          pkgs = import nixpkgs { inherit system; };
        in
        {
          cached = pkgs.hello;
          verificationTools = pkgs.symlinkJoin {
            name = "nixos-builder-verification-tools";
            paths = with pkgs; [
              bash
              coreutils
              curl
              gawk
              gnugrep
              python3Minimal
              qemu_kvm
              util-linux
            ];
            postBuild = ''
              ln -s ${pkgs.OVMF.fd.firmware} "$out/bin/nixos-builder-firmware"
              ln -s ${pkgs.OVMF.fd.variables} "$out/bin/nixos-builder-variables"
            '';
          };
          image = nixpkgs.lib.overrideDerivation
            self.nixosConfigurations.${system}.config.system.build.images.raw-efi (
            old: {
              # The pinned vmTools QEMU command falls back to TCG without KVM.
              requiredSystemFeatures = nixpkgs.lib.remove "kvm" (old.requiredSystemFeatures or [ ]);
            }
          );
          probe = pkgs.runCommand "nixos-builder-probe" { } ''
            mkdir -p "$out"
            echo NIXOS_BUILDER_PACKAGE_OK > "$out/result"
          '';
        }
      );
    };
}
