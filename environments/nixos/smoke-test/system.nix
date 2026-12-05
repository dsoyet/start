{
  config,
  lib,
  modulesPath,
  pkgs,
  ...
}:

let
  platform = pkgs.stdenv.hostPlatform;
  efiArch = platform.efiArch;
  serial = if platform.isAarch64 then "ttyAMA0" else "ttyS0";
in
{
  imports = [
    (modulesPath + "/profiles/minimal.nix")
    (modulesPath + "/profiles/qemu-guest.nix")
    (modulesPath + "/image/repart.nix")
  ];

  system.stateVersion = "26.11";
  networking.hostName = "nixos-builder-smoke";
  boot.initrd.systemd.enable = true;
  boot.kernelParams = [ "console=${serial},115200" ];
  boot.loader.grub.enable = false;
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = false;

  fileSystems."/" = {
    device = "/dev/disk/by-label/nixos";
    fsType = "ext4";
  };
  fileSystems."/boot" = {
    device = "/dev/disk/by-label/ESP";
    fsType = "vfat";
  };

  systemd.services.nixos-builder-smoke = {
    description = "Report a complete NixOS boot to the serial console";
    wantedBy = [ "multi-user.target" ];
    after = [ "local-fs.target" ];
    serviceConfig = {
      Type = "oneshot";
      StandardOutput = "journal+console";
    };
    unitConfig.SuccessAction = "poweroff";
    script = ''
      echo NIXOS_BUILDER_BOOT_OK
    '';
  };

  image.repart = {
    enable = true;
    name = "nixos-builder-smoke";
    partitions = {
      "00-esp" = {
        contents = {
          "/EFI/BOOT/BOOT${lib.toUpper efiArch}.EFI".source =
            "${pkgs.systemd}/lib/systemd/boot/efi/systemd-boot${efiArch}.efi";
          "/EFI/Linux/${config.system.boot.loader.ukiFile}".source =
            "${config.system.build.uki}/${config.system.boot.loader.ukiFile}";
        };
        repartConfig = {
          Type = "esp";
          Format = "vfat";
          Label = "ESP";
          SizeMinBytes = "256M";
        };
      };
      "10-root" = {
        storePaths = [ config.system.build.toplevel ];
        repartConfig = {
          Type = "root";
          Format = "ext4";
          Label = "nixos";
          Minimize = "guess";
        };
      };
    };
  };
}
