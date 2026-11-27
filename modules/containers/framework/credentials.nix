# Secrets a container gets as system credentials, because its dynamic UID range hides
# who owns a file on the host. A new value restarts the container to load it.
{ config, lib, ... }:
let
  host = config;
in
{
  options.containers = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule (
        { config, ... }:
        {
          options.credentials = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
            example = [ "example-password" ];
            description = "Names of sops secrets to load into the container, under the same names.";
          };

          config.extraFlags = map (
            id: "--load-credential=${id}:${host.sops.secrets.${id}.path}"
          ) config.credentials;
        }
      )
    );
  };

  config = {
    sops.secrets = lib.mkMerge (
      lib.mapAttrsToList (
        name: c:
        lib.genAttrs c.credentials (_: {
          restartUnits = [ "container@${name}.service" ];
        })
      ) config.containers
    );

    # On a fresh install the secrets only arrive with `just secrets-push` and the next deploy, and
    # sops-nix restarts nothing for that first decryption. Until then a container skips its start
    # instead of failing every few seconds, and it starts once they show up.
    systemd = lib.mkMerge (
      lib.mapAttrsToList (
        name: c:
        let
          paths = map (id: config.sops.secrets.${id}.path) c.credentials;
          target = "container-${name}-credentials";
        in
        lib.mkIf (c.credentials != [ ]) {
          services."container@${name}".unitConfig.ConditionPathExists = paths;
          paths.${target} = {
            wantedBy = [ "paths.target" ];
            pathConfig = {
              PathExists = paths;
              Unit = "${target}.target";
            };
          };
          targets.${target}.wants = [ "container@${name}.service" ];
        }
      ) config.containers
    );
  };
}
