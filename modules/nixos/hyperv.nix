# Shared by the Generation 2 Hyper-V VMs. Their disk layout and hardware are
# fixed, so they need no generated hardware config.
{ lib, ... }:
{
  imports = [ ./hyperv-disks.nix ];

  hyperv.diskGiB.main = lib.mkDefault 512;

  virtualisation.hypervGuest.enable = true;
  nixpkgs.hostPlatform = "x86_64-linux";

  # The driver behind the Guest Service Interface, which hv-fcopy uses.
  boot.kernelModules = [ "uio_hv_generic" ];

  # Hyper-V keeps the RTC in the host's local time, but rtc_cmos reads it as UTC. Without the
  # driver, only Hyper-V's time sync sets the clock at boot.
  boot.blacklistedKernelModules = [ "rtc_cmos" ];

  # nixpkgs prefixes this condition with /dev/vmbus/, so hv-fcopy never starts.
  systemd.services.hv-fcopy.unitConfig.ConditionPathExists = [
    ""
    "/sys/bus/vmbus/devices/eb765408-105f-49b6-b4aa-c123b64d17d4/uio"
  ];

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
}
