# A host unit that gives a container a certificate from certificate.nix. It runs at boot and
# after each renewal, and only once Let's Encrypt has issued one.
{
  config,
  lib,
  pkgs,
}:
{
  # The container's name.
  container,
  # The name in security.acme.certs.
  certificate,
  # The unit's description.
  description,
  # Packages `text` needs on its PATH, besides coreutils.
  runtimeInputs,
  # Shell, given { certDir, hostDir }, that copies files into the container's data directory with
  # `place SRC DST`, which leaves the copy owned by the container's host user.
  text,
}:
let
  certDir = config.security.acme.certs.${certificate}.directory;
  hostDir = import ./framework/host-dir.nix container;
  name = "${container}-certificate";
  script = pkgs.writeShellApplication {
    inherit name;
    runtimeInputs = [ pkgs.coreutils ] ++ runtimeInputs;
    text = ''
      # Until then the ACME directory only holds a self-signed certificate.
      if [ ! -e ${certDir}/acme-success ]; then
        echo "No issued certificate yet."
        exit 0
      fi

      # Leftovers from a run that was killed before its trap ran.
      rm -f -- ${hostDir}/.certificate.*

      # Copies a file to the container, staged in the same file system so the rename is atomic.
      tmp=
      trap '[[ -z $tmp ]] || rm -f -- "$tmp"' EXIT
      place() {
        tmp=$(mktemp ${hostDir}/.certificate.XXXXXX)
        # Chown last: changing the mode of a file root doesn't own needs CAP_FOWNER.
        cp -- "$1" "$tmp"
        chown -h -- ${container}:${container} "$tmp"
        mv -- "$tmp" "$2"
        tmp=
      }

      ${text { inherit certDir hostDir; }}
    '';
  };
in
{
  # A restart, not a reload, so a unit that failed earlier runs again too.
  security.acme.certs.${certificate}.postRun = "systemctl --no-block restart ${name}.service";

  systemd.services.${name} = {
    inherit description;
    wantedBy = [ "multi-user.target" ];
    # The container's start creates the directory.
    after = [ "container@${container}.service" ];
    unitConfig = {
      RequiresMountsFor = hostDir;
      # Retries until the container's data directory exists, which can take a while on a fresh install.
      StartLimitIntervalSec = 0;
    };
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = lib.getExe script;
      Restart = "on-failure";
      RestartSec = 30;
      # Root, as only root can enter the data directories, with just the rights to reach the
      # container's directory and hand it the files.
      CapabilityBoundingSet = [
        "CAP_DAC_OVERRIDE"
        "CAP_CHOWN"
      ];
      UMask = "0077";
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ReadWritePaths = "-${hostDir}";
      ProtectHome = true;
      PrivateTmp = true;
      PrivateDevices = true;
      PrivateNetwork = true;
      RestrictAddressFamilies = "AF_UNIX";
      LockPersonality = true;
      RestrictNamespaces = true;
      RestrictRealtime = true;
      RestrictSUIDSGID = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectControlGroups = true;
    };
  };
}
