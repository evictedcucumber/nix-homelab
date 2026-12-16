# Prometheus in a container, scraping the host's cAdvisor for the host's and every container's
# resource use, and itself. Nothing outside the container's network reaches it but Grafana: a
# Caddy in the container serves it over TLS on its own address, and Prometheus itself listens on
# loopback.
{ config, lib, ... }:
let
  domain = config.networking.domain;
  dataDir = "/var/lib/prometheus";
  address = "10.233.0.5";
  port = 9443;
  # The framework names the container's user after the container, and the module's is the same.
  user = "prometheus";
  caddyDir = "${dataDir}/caddy";
  # The host's cAdvisor front, which only accepts this name.
  cadvisor = config.services.cadvisor;
in
{
  imports = [ ../framework ];

  containers.prometheus = {
    localAddress = address;
    uid = 3003;
    inherit dataDir;

    config = {
      # Only Grafana, which queries it.
      containerFirewall.allowFrom.grafana = [ port ];
      containerFirewall.hostPorts = [ cadvisor.tlsPort ];

      services.prometheus = {
        enable = true;
        listenAddress = "127.0.0.1";
        # Below /var/lib, where the module keeps it, not the `prometheus2` it defaults to.
        stateDir = user;
        retentionTime = "15d";
        globalConfig.scrape_interval = "15s";
        scrapeConfigs = [
          {
            job_name = "cadvisor";
            scheme = "https";
            tls_config = {
              server_name = cadvisor.tlsServerName;
              # Its certificate is of its own CA, as the proxy's backends' are.
              insecure_skip_verify = true;
            };
            static_configs = [
              { targets = [ "${config.containers.prometheus.hostAddress}:${toString cadvisor.tlsPort}" ]; }
            ];
          }
          {
            job_name = "prometheus";
            static_configs = [ { targets = [ "127.0.0.1:9090" ]; } ];
          }
        ];
      };

      # The module gives its user the uid and gid the framework gives the container's user.
      users.users.${user}.uid = lib.mkForce 1000;
      users.groups.${user}.gid = lib.mkForce 1000;

      services.caddy = {
        enable = true;
        inherit user;
        group = user;
        dataDir = caddyDir;
        enableReload = false;
        globalConfig = ''
          admin off
          # No port 80 here, and nothing to trust: Grafana checks no certificate either.
          auto_https disable_redirects
          skip_install_trust
          # For a client that sends no server name, as Grafana's datasource may not.
          default_sni prometheus.${domain}
          servers {
            protocols h1 h2
          }
        '';
        # A certificate of its own CA, for the name Grafana connects with.
        virtualHosts."https://prometheus.${domain}:${toString port}".extraConfig = ''
          bind ${address}
          tls internal {
            protocols tls1.3
            curves x25519mlkem768
          }

          reverse_proxy 127.0.0.1:9090
        '';
      };

      systemd.tmpfiles.rules = [ "d ${caddyDir} 0700 ${user} ${user} -" ];
      systemd.services.caddy = {
        # The module only sets the home of the user it creates, which isn't this one.
        environment = {
          XDG_DATA_HOME = caddyDir;
          XDG_CONFIG_HOME = caddyDir;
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
  };
}
