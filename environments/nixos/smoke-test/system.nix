{
  modulesPath,
  pkgs,
  ...
}:

let
  platform = pkgs.stdenv.hostPlatform;
  serial = if platform.isAarch64 then "ttyAMA0" else "ttyS0";
in
{
  imports = [
    (modulesPath + "/profiles/minimal.nix")
    (modulesPath + "/profiles/qemu-guest.nix")
  ];

  system.stateVersion = "26.11";
  networking.hostName = "nixos-builder-smoke";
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

  image.modules.raw-efi.image.baseName = "nixos-builder-smoke";
}
