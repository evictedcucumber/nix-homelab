# Disk layout for the managed Hyper-V VMs, all dynamic VHDX: a 512 GiB system disk for the
# OS, configuration and service data, and two 8 TiB data disks mirrored into one 8 TiB media
# array. Follows the separate file systems and mount options of the hardening benchmarks,
# plus /nix and the containers. Most of vg0 stays unassigned for growing a volume later.
{ lib, pkgs, ... }:
let
  noSpecial = [
    "nodev"
    "nosuid"
  ];
  noExec = noSpecial ++ [ "noexec" ];
  mediaMember = device: {
    inherit device;
    type = "disk";
    content = {
      type = "gpt";
      partitions.media = {
        size = "100%";
        content = {
          type = "mdraid";
          name = "media";
        };
      };
    };
  };
in
{
  disko.devices.disk.main.content.partitions.lvm = {
    size = "100%";
    content = {
      type = "lvm_pv";
      vg = "vg0";
    };
  };

  disko.devices.lvm_vg.vg0 = {
    type = "lvm_vg";
    lvs =
      lib.mapAttrs
        (
          _:
          {
            size,
            mountpoint,
            mountOptions ? [ "defaults" ],
          }:
          {
            inherit size;
            content = {
              type = "filesystem";
              format = "ext4";
              inherit mountpoint mountOptions;
            };
          }
        )
        {
          root = {
            size = "4G";
            mountpoint = "/";
          };
          nix = {
            size = "64G";
            mountpoint = "/nix";
            mountOptions = [ "noatime" ];
          };
          home = {
            size = "4G";
            mountpoint = "/home";
            mountOptions = noSpecial;
          };
          tmp = {
            size = "2G";
            mountpoint = "/tmp";
            mountOptions = noExec;
          };
          var = {
            size = "6G";
            mountpoint = "/var";
            mountOptions = noSpecial;
          };
          var_tmp = {
            size = "2G";
            mountpoint = "/var/tmp";
            mountOptions = noExec;
          };
          var_log = {
            size = "6G";
            mountpoint = "/var/log";
            mountOptions = noExec;
          };
          # Own volumes, so containers can't fill /var. Container roots run setuid programs.
          containers = {
            size = "64G";
            mountpoint = "/var/lib/nixos-containers";
          };
          container_data = {
            size = "32G";
            mountpoint = "/var/lib/container-data";
            mountOptions = noSpecial;
          };
        };
  };

  hyperv.diskGiB = {
    media1 = 8192;
    media2 = 8192;
  };

  disko.devices.disk.media1 = mediaMember "/dev/sdb";
  disko.devices.disk.media2 = mediaMember "/dev/sdc";

  # Images, videos, ISOs and other large files. --assume-clean skips the initial sync, which
  # would fill both VHDX files. That is only right for blank members, so reinstall on fresh
  # VHDX: on reused disks the mirror halves can differ until a `check` or `repair` run.
  # XFS allocates inodes on demand, so the VHDX only grow with the data written.
  disko.devices.mdadm.media = {
    type = "mdadm";
    level = 1;
    metadata = "1.2";
    extraArgs = [ "--assume-clean" ];
    content = {
      type = "filesystem";
      format = "xfs";
      mountpoint = "/srv/media";
      # Boot without it, rather than to an emergency shell that the locked root can't open.
      mountOptions = noExec ++ [
        "nofail"
        "x-systemd.device-timeout=30s"
      ];
    };
  };

  # mdmonitor needs somewhere to report to.
  boot.swraid.mdadmConf = "PROGRAM ${pkgs.writeShellScript "mdadm-event" ''
    ${pkgs.util-linux}/bin/logger -t mdadm -p daemon.warning "$1 on $2 $3"
  ''}";

  # Members can write to it without sudo, and new files keep the group.
  # Pinned so the group's id stays the same across hosts and reinstalls.
  users.groups.media = {
    gid = 1500;
    members = import ./login-users.nix;
  };
  systemd.services.media-permissions = {
    description = "Let the media group write to /srv/media";
    wantedBy = [ "multi-user.target" ];
    unitConfig = {
      RequiresMountsFor = "/srv/media";
      ConditionPathIsMountPoint = "/srv/media";
    };
    serviceConfig = {
      Type = "oneshot";
      # FSETID keeps the setgid bit, as root isn't in the media group. RestrictSUIDSGID would
      # block setting it.
      CapabilityBoundingSet = "CAP_CHOWN CAP_FSETID";
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ReadWritePaths = "/srv/media";
      ProtectHome = true;
      PrivateTmp = true;
      PrivateDevices = true;
      PrivateNetwork = true;
      RestrictAddressFamilies = "AF_UNIX";
      SystemCallArchitectures = "native";
      SystemCallFilter = "@system-service";
      MemoryDenyWriteExecute = true;
      LockPersonality = true;
      RestrictNamespaces = true;
      RestrictRealtime = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectControlGroups = true;
    };
    script = "chown root:media /srv/media && chmod 2775 /srv/media";
  };

  # The mount is nofail, so lock the empty mountpoint: if the array is missing, nothing,
  # not even root, can write to the system disk in its place.
  systemd.services.media-mountpoint-lock = {
    description = "Make the /srv/media mountpoint immutable";
    wantedBy = [ "local-fs.target" ];
    before = [ "srv-media.mount" ];
    after = [ "systemd-remount-fs.service" ];
    unitConfig = {
      DefaultDependencies = false;
      ConditionPathIsMountPoint = "!/srv/media";
    };
    # No read-only system or private /tmp: it writes to / and runs before /tmp is mounted.
    serviceConfig = {
      Type = "oneshot";
      CapabilityBoundingSet = "CAP_LINUX_IMMUTABLE";
      NoNewPrivileges = true;
      RestrictAddressFamilies = "AF_UNIX";
      SystemCallArchitectures = "native";
      SystemCallFilter = "@system-service";
      MemoryDenyWriteExecute = true;
      LockPersonality = true;
      RestrictNamespaces = true;
      RestrictRealtime = true;
      RestrictSUIDSGID = true;
    };
    script = "mkdir -p /srv/media && ${pkgs.e2fsprogs}/bin/chattr +i /srv/media";
  };

  boot.specialFileSystems."/dev/shm".options = [ "noexec" ];
}
