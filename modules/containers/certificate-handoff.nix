# A host unit that gives a container the certificate: `text` writes files into the container's
# data directory, as the container's own host user, which owns them. It runs at boot and after
# each renewal, and only once Let's Encrypt has issued one.
{
  config,
  lib,
  pkgs,
}:
{
  container,
  description,
  runtimeInputs,
  text,
}:
let
  domain = config.networking.domain;
  certDir = config.security.acme.certs.${domain}.directory;
  hostDir = import ./framework/host-dir.nix container;
  name = "${container}-certificate";
  script = pkgs.writeShellApplication {
    inherit name runtimeInputs;
    text = ''
      # Until then the module only has a self-signed certificate.
      if [ ! -e ${certDir}/acme-success ]; then
        echo "No issued certificate yet."
        exit 0
      fi

      ${text { inherit certDir hostDir; }}
    '';
  };
in
{
  # A restart, not a reload, so a unit that failed earlier runs again too.
  security.acme.certs.${domain}.postRun = "systemctl --no-block restart ${name}.service";

  systemd.services.${name} = {
    inherit description;
    wantedBy = [ "multi-user.target" ];
    # The container's start creates the directory.
    after = [ "container@${container}.service" ];
    unitConfig.RequiresMountsFor = hostDir;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = lib.getExe script;
      # The container's own user on the host, which owns the files. The acme group can read
      # the key.
      User = container;
      Group = container;
      SupplementaryGroups = "acme";
      UMask = "0077";
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ReadWritePaths = hostDir;
      ProtectHome = true;
      PrivateTmp = true;
      PrivateDevices = true;
      PrivateNetwork = true;
      RestrictAddressFamilies = "AF_UNIX";
      CapabilityBoundingSet = "";
      AmbientCapabilities = "";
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
