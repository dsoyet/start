{
  description = "NixOS Builder smoke test";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

  outputs =
    { nixpkgs, ... }:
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
          probe = pkgs.runCommand "nixos-builder-probe" { } ''
            mkdir -p "$out"
            echo NIXOS_BUILDER_PACKAGE_OK > "$out/result"
          '';
        }
      );
    };
}
