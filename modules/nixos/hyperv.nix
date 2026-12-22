# Shared by the Generation 2 Hyper-V VMs. Their disk layout and hardware are
# fixed, so they need no generated hardware config.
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

  config = {
    hyperv.diskGiB.main = lib.mkDefault 512;

    virtualisation.hypervGuest.enable = true;
    nixpkgs.hostPlatform = "x86_64-linux";

    # Hyper-V keeps the RTC in the host's local time, but rtc_cmos reads it as UTC. Without the
    # driver, only Hyper-V's time sync sets the clock at boot.
    boot.blacklistedKernelModules = [ "rtc_cmos" ];

    boot.loader = {
      systemd-boot.enable = true;
      # Puts the installed system ahead of the DVD in the firmware's boot order.
      efi.canTouchEfiVariables = true;
    };

    # Internal switches have no DHCP, so each host sets its own address and gateway.
    networking = {
      useDHCP = false;
      usePredictableInterfaceNames = false;
    };

    disko.devices.disk.main = {
      device = "/dev/sda";
      type = "disk";
      content = {
        type = "gpt";
        partitions = {
          ESP = {
            type = "EF00";
            size = "512M";
            content = {
              type = "filesystem";
              format = "vfat";
              mountpoint = "/boot";
              mountOptions = [ "umask=0077" ];
            };
          };
        };
      };
    };

    # Never bump: it is the release the host was first installed from, not the one it runs.
    system.stateVersion = "26.11";
  };
}
