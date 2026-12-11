# Restarts a container, after five seconds and with no limit, whenever it stops, which a failed
# service inside it can't do alone.
{ config, lib, ... }:
{
  # A clean exit inside the container counts as success, so on-failure wouldn't restart it.
  config.systemd.services = lib.mapAttrs' (
    name: _:
    lib.nameValuePair "container@${name}" {
      startLimitIntervalSec = 0;
      serviceConfig = {
        Restart = lib.mkForce "always";
        RestartSec = 5;
      };
    }
  ) config.containers;
}
