# The disk sizes the auto-installer checks before wiping.
{ lib, ... }:
{
  options.hyperv.diskGiB = lib.mkOption {
    type = lib.types.attrsOf lib.types.ints.positive;
    default = { };
    example.main = 512;
    description = ''
      Size in GiB of each disko disk, by name. Kernel names like /dev/sdb aren't guaranteed
      to stay the same disk, so the installer wipes only disks of exactly this size.
      Must match the VHDX sizes in scripts/hyper-v/create-nix-vm.ps1.
    '';
  };
}
