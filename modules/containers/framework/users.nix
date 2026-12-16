# Each container gets a user of its own on the host, and the same files belong to a service user
# with UID 1000 inside. Nspawn's owneridmap maps only that one ID, so even the container's root
# is confined to the container's host user when it writes to the data directory.
{ config, lib, ... }:
let
  inherit (config) containers;
  withData = lib.filterAttrs (_: c: c.dataDir != null) containers;
  hostDir = import ./host-dir.nix;
  nspawnFlags = import ./nspawn-flags.nix;
in
{
  options.containers = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule (
        { name, config, ... }:
        {
          options = {
            uid = lib.mkOption {
              type = lib.types.ints.between 3000 3999;
              example = 3000;
              description = "UID and GID of the container's user on the host. Unique per container.";
            };

            dataDir = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              example = "/var/lib/web";
              description = "Absolute path in the container that the host keeps at ${hostDir "<name>"}.";
            };

            dataSubdirs = lib.mkOption {
              type = lib.types.listOf (lib.types.strMatching "[A-Za-z0-9_-][A-Za-z0-9_.-]*");
              default = [ ];
              example = [ "cache" ];
              description = "Directories in dataDir that the host creates for UID 1000 before the container starts. The container's root can't create them, as owneridmap maps no other ID.";
            };
          };

          config = {
            extraFlags = lib.optional (config.dataDir != null) (nspawnFlags.bind name config.dataDir);

            config = {
              users.users.${name} = {
                isSystemUser = true;
                uid = 1000;
                group = name;
              };
              users.groups.${name}.gid = 1000;
            };
          };
        }
      )
    );
  };

  config = lib.mkIf (containers != { }) {
    assertions = lib.mapAttrsToList (name: c: {
      assertion = c.dataSubdirs == [ ] || c.dataDir != null;
      message = "containers.${name}.dataSubdirs needs containers.${name}.dataDir.";
    }) containers;

    users.users = lib.mapAttrs (name: c: {
      isSystemUser = true;
      inherit (c) uid;
      group = name;
    }) containers;
    users.groups = lib.mapAttrs (_: c: { gid = c.uid; }) containers;

    systemd.tmpfiles.rules = [ "d ${dirOf (hostDir "")} 0700 root root -" ];

    # Here rather than in tmpfiles, so both exist before nspawn binds them. Nspawn makes a missing
    # mountpoint as the container's root, which would map the host user to root. With idmapped
    # ownership, UID 1000 on disk is the container's own 1000.
    systemd.services = lib.mapAttrs' (
      name: c:
      lib.nameValuePair "container@${name}" {
        preStart =
          let
            root = "/var/lib/nixos-containers/${name}";
            data = lib.escapeShellArg "${root}${c.dataDir}";
          in
          ''
            install -d -o ${toString c.uid} -g ${toString c.uid} -m 0700 ${lib.escapeShellArg (hostDir name)}
            # The container writes this tree, so a symlink in it could aim root's mkdir and chown at the host.
            # The container is stopped now, so nothing can plant one after this check.
            [ "$(realpath -m -- ${data})" = ${data} ] || { echo "Symlink in the container's data path." >&2; exit 1; }
            mkdir -p ${lib.escapeShellArg "${root}${dirOf c.dataDir}"}
            install -d -o 1000 -g 1000 -m 0700 ${data}
          ''
          + lib.concatMapStrings (
            dir:
            let
              path = lib.escapeShellArg "${hostDir name}/${dir}";
            in
            ''
              [ "$(realpath -m -- ${path})" = ${path} ] || { echo "Symlink in the container's data path." >&2; exit 1; }
              install -d -o ${toString c.uid} -g ${toString c.uid} -m 0700 -- ${path}
            ''
          ) c.dataSubdirs;
      }
    ) withData;
  };
}
