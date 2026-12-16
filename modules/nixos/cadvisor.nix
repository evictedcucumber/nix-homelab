# Per-container and host resource metrics for Prometheus. cAdvisor can't serve TLS and listens
# on loopback only; a Caddy in front serves it over TLS 1.3 with post-quantum key exchange at the
# address containers reach the host at. A container needs `containerFirewall.hostPorts` for
# the port. The address exists only while a container's veth is up, so systemd holds the
# socket, with FreeBind, and starts the Caddy on the first connection.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.cadvisor;
  hostAddress = "10.233.0.1";
  name = "cadvisor-tls";
  stateDir = "/var/lib/${name}";

  caddyfile = pkgs.writeText "${name}.Caddyfile" ''
    {
      admin off
      # No port 80 here, and nothing to trust: Prometheus checks no certificate either.
      auto_https disable_redirects
      skip_install_trust
      servers {
        protocols h1 h2
      }
    }

    # Clients must send this name as the server name. The bare address matches the Host
    # that Prometheus sends, as it scrapes by address.
    https://${cfg.tlsServerName}:${toString cfg.tlsPort}, https://${hostAddress}:${toString cfg.tlsPort} {
      bind fd/3
      tls internal {
        protocols tls1.3
        curves x25519mlkem768
      }

      # Only what Prometheus scrapes, not cAdvisor's web interface or API.
      @metrics path /metrics
      handle @metrics {
        reverse_proxy ${cfg.listenAddress}:${toString cfg.port}
      }

      handle {
        abort
      }
    }
  '';
in
{
  options.services.cadvisor = {
    tlsPort = lib.mkOption {
      type = lib.types.port;
      default = 8081;
      description = "TCP port, on the address containers reach the host at, where cAdvisor is served over TLS.";
    };

    tlsServerName = lib.mkOption {
      type = lib.types.str;
      default = "cadvisor.${config.networking.domain}";
      defaultText = lib.literalExpression ''"cadvisor.''${config.networking.domain}"'';
      description = "The name in the TLS certificate, which clients must send as the server name.";
    };
  };

  config = {
    services.cadvisor = {
      enable = true;
      listenAddress = "127.0.0.1";
      port = 8082;
      extraOptions = [
        "-housekeeping_interval=15s"
        "-enable_metrics=cpu,memory,network,diskIO"
      ];
    };

    systemd.sockets.${name} = {
      wantedBy = [ "sockets.target" ];
      listenStreams = [ "${hostAddress}:${toString cfg.tlsPort}" ];
      socketConfig.FreeBind = true;
    };

    systemd.services.${name} = {
      requires = [ "cadvisor.service" ];
      after = [ "cadvisor.service" ];
      environment = {
        XDG_DATA_HOME = stateDir;
        XDG_CONFIG_HOME = stateDir;
      };
      serviceConfig = {
        ExecStart = "${lib.getExe pkgs.caddy} run --config ${caddyfile} --adapter caddyfile";
        DynamicUser = true;
        StateDirectory = name;
        StateDirectoryMode = "0700";
        CapabilityBoundingSet = "";
        NoExecPaths = "/";
        ExecPaths = "/nix/store";
        UMask = "0077";
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        ProtectProc = "invisible";
        ProcSubset = "pid";
        RestrictAddressFamilies = "AF_INET AF_INET6 AF_UNIX AF_NETLINK";
        SystemCallArchitectures = "native";
        SystemCallFilter = [
          "@system-service"
          "~@privileged @resources"
        ];
        SystemCallErrorNumber = "EPERM";
        MemoryDenyWriteExecute = true;
        LockPersonality = true;
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        RemoveIPC = true;
        ProtectClock = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectControlGroups = true;
      };
    };
  };
}
