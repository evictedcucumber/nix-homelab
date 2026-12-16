# A Caddy in the container that serves its app over TLS 1.3 with X25519MLKEM768 only, with a
# certificate of its own CA. The app listens on loopback, and clients connect to this address.
{ config, lib, ... }:
let
  cfg = config.tlsFront;
in
{
  options.tlsFront = {
    enable = lib.mkEnableOption "the TLS front";

    serverName = lib.mkOption {
      type = lib.types.str;
      example = "app.example.org";
      description = "The name clients connect with, which the certificate is for.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      description = "The port it listens on.";
    };

    bindAddress = lib.mkOption {
      type = lib.types.str;
      description = "The container's address it listens on.";
    };

    upstream = lib.mkOption {
      type = lib.types.str;
      example = "127.0.0.1:8080";
      description = "The app's loopback address and port.";
    };

    user = lib.mkOption {
      type = lib.types.str;
      description = "The user and group Caddy runs as.";
    };

    dataDir = lib.mkOption {
      type = lib.types.path;
      description = "Caddy's state directory, which the host creates (containers.<name>.dataSubdirs).";
    };

    trustedProxy = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "The address of a proxy whose X-Forwarded-For the app sees as the client's.";
    };

    defaultSni = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "The name to serve for a client that sends no server name.";
    };

    extraSiteConfig = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = "Caddyfile directives that run before the request reaches the app.";
    };
  };

  config = lib.mkIf cfg.enable {
    services.caddy = {
      enable = true;
      inherit (cfg) user dataDir;
      group = cfg.user;
      enableReload = false;
      globalConfig = ''
        admin off
        # No port 80 here, and nothing to trust: the clients check no certificate either.
        auto_https disable_redirects
        skip_install_trust
        ${lib.optionalString (cfg.defaultSni != null) "default_sni ${cfg.defaultSni}"}
        servers {
          protocols h1 h2
          ${lib.optionalString (cfg.trustedProxy != null) "trusted_proxies static ${cfg.trustedProxy}/32"}
        }
      '';
      virtualHosts."https://${cfg.serverName}:${toString cfg.port}" = {
        # For clients that connect by address, such as Grafana to Prometheus.
        serverAliases = [ "https://${cfg.bindAddress}:${toString cfg.port}" ];
        extraConfig = ''
          bind ${cfg.bindAddress}
          tls internal {
            protocols tls1.3
            curves x25519mlkem768
          }

          ${cfg.extraSiteConfig}
          reverse_proxy ${cfg.upstream}
        '';
      };
    };

    systemd.services.caddy = {
      # The module only sets the home of the user it creates, which isn't this one.
      environment = {
        XDG_DATA_HOME = cfg.dataDir;
        XDG_CONFIG_HOME = cfg.dataDir;
      };
      serviceConfig = {
        # The port is above 1024, so it needs none. The package's unit grants some.
        AmbientCapabilities = lib.mkForce [ "" ];
        CapabilityBoundingSet = lib.mkForce "";
        NoExecPaths = "/";
        ExecPaths = "/nix/store";
        UMask = "0077";
        ProtectSystem = "strict";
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
