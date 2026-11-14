# Boots straight into an unattended install of `target`, which wipes its disks.
{ target }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (target.config.system.build) destroyFormatMount toplevel;
  devices = lib.mapAttrsToList (_: disk: disk.device) target.config.disko.devices.disk;
  # The Name that scripts/hyper-v/create-nix-vm.ps1 gives the VM.
  vmName = "[nix] ${target.config.networking.fqdnOrHostName}";
in
{
  virtualisation.hypervGuest.enable = true;
  nixpkgs.hostPlatform = "x86_64-linux";

  # Everything the install needs is on the ISO, so it works without a network.
  isoImage.storeContents = [
    destroyFormatMount
    toplevel
  ];

  systemd.services.auto-install = {
    description = "Unattended install of ${target.config.networking.hostName}";
    wantedBy = [ "multi-user.target" ];
    environment.HOME = "/root";
    path = [
      config.nix.package
      config.system.build.nixos-install
      pkgs.kmod
      pkgs.util-linux
    ];
    serviceConfig = {
      Type = "oneshot";
      StandardOutput = "journal+console";
      StandardError = "journal+console";
    };
    script = ''
      if [ "$(${pkgs.systemd}/bin/systemd-detect-virt)" != microsoft ]; then
        echo "Refusing to wipe the disks: not running in a Hyper-V VM." >&2
        exit 1
      fi

      # Hyper-V's data exchange service gives the guest its VM's name, shortly after boot.
      pool=/var/lib/hyperv/.kvp_pool_3
      name=
      for _ in {1..60}; do
        if [ -r "$pool" ]; then
          name=$(tr -s '\0' '\n' < "$pool" | grep -x -A1 VirtualMachineName | tail -n +2)
        fi
        [ -n "$name" ] && break
        sleep 1
      done
      if [ "$name" != ${lib.escapeShellArg vmName} ]; then
        echo "Refusing to wipe the disks: this VM is '$name', not '${vmName}'." >&2
        exit 1
      fi

      # The disks can appear after this unit starts. If one never does, disko fails.
      for device in ${lib.escapeShellArgs devices}; do
        for _ in {1..60}; do
          [ -b "$device" ] && break
          sleep 1
        done
      done

      ${destroyFormatMount}/bin/disko-destroy-format-mount --yes-wipe-all-disks
      nixos-install --system ${toplevel} --no-root-password --no-channel-copy
      umount -R /mnt
      ${pkgs.systemd}/bin/systemctl reboot
    '';
  };
}
