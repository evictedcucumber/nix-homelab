# Grafana in a container, for the dashboards over the metrics in Prometheus. The proxy forwards
# grafana.<domain> to a Caddy in the same container, which serves it over TLS. Grafana itself
# listens on loopback. Sign-in is only through Pocket ID: there is no local admin, so no password.
{ config, lib, ... }:
let
  domain = config.networking.domain;
  proxy = config.containers.proxy.localAddress;
  prometheus = config.containers.prometheus.localAddress;
  dataDir = "/var/lib/grafana";
  address = "10.233.0.6";
  port = 8443;
  # The framework names the container's user after the container, and the module's is the same.
  user = "grafana";
  caddyDir = "${dataDir}/caddy";
  pocketId = "https://id.${domain}";
  # The unit's own copies, which its user can read, of the secrets the host passes in.
  credentialsDir = "/run/credentials/grafana.service";
in
{
  imports = [ ../framework ];

  containers.grafana = {
    localAddress = address;
    uid = 3004;
    inherit dataDir;
    credentials = [
      "grafana-sso-client-secret"
      "grafana-secret-key"
    ];

    config = {
      # Only the proxy, which forwards grafana.<domain>.
      containerFirewall.allowFrom.proxy = [ port ];

      # Prometheus, and Pocket ID's sign-in endpoints at id.<domain>, which the zone points to the proxy's address.
      containerFirewall.extraOutputRules = ''
        ip daddr ${prometheus} tcp dport 9443 accept
      ''
      + lib.optionalString (
        config.containers.proxy.lan.address != null
      ) "ip daddr ${config.containers.proxy.lan.address} tcp dport 443 accept";

      services.grafana = {
        enable = true;
        settings = {
          server = {
            http_addr = "127.0.0.1";
            http_port = 3000;
            domain = "grafana.${domain}";
            root_url = "https://grafana.${domain}/";
          };
          security = {
            secret_key = "$__file{${credentialsDir}/grafana-secret-key}";
            # Pocket ID is the only way in.
            disable_initial_admin_creation = true;
            cookie_secure = true;
            disable_gravatar = true;
          };
          users.allow_sign_up = false;
          auth = {
            disable_login_form = true;
            login_maximum_inactive_lifetime_duration = "1d";
            login_maximum_lifetime_duration = "7d";
          };
          "auth.basic".enabled = false;
          # Members of grafana_admins, the only ones Pocket ID lets sign in, become server admins.
          "auth.generic_oauth" = {
            enabled = true;
            name = "Pocket ID";
            client_id = "grafana";
            client_secret = "$__file{${credentialsDir}/grafana-sso-client-secret}";
            scopes = "openid profile email groups";
            auth_url = "${pocketId}/authorize";
            token_url = "${pocketId}/api/oidc/token";
            api_url = "${pocketId}/api/oidc/userinfo";
            use_pkce = true;
            allow_sign_up = true;
            auto_login = true;
            login_attribute_path = "preferred_username";
            groups_attribute_path = "groups";
            role_attribute_path = "contains(groups[*], 'grafana_admins') && 'GrafanaAdmin'";
            role_attribute_strict = true;
            allow_assign_grafana_admin = true;
          };
          analytics = {
            reporting_enabled = false;
            check_for_updates = false;
            check_for_plugin_updates = false;
            feedback_links_enabled = false;
          };
          news.news_feed_enabled = false;
          # Nothing scrapes Grafana, and nothing is shared outside the sign-in.
          metrics.enabled = false;
          public_dashboards.enabled = false;
          snapshots.external_enabled = false;
          # Otherwise it installs apps from grafana.com in the background.
          plugins.preinstall_disabled = true;
        };

        provision = {
          datasources.settings.datasources = [
            {
              name = "Prometheus";
              type = "prometheus";
              uid = "prometheus";
              url = "https://${prometheus}:9443";
              isDefault = true;
              jsonData = {
                # Its Caddy only has a certificate of its own CA, and needs the name it is for.
                tlsSkipVerify = true;
                serverName = "prometheus.${domain}";
                timeInterval = "15s";
              };
            }
          ];
          dashboards.settings.providers = [
            {
              name = "homelab";
              disableDeletion = true;
              options.path = ./dashboards;
            }
          ];
        };
      };

      # The module gives its user the uid the framework gives the container's user.
      users.users.${user}.uid = lib.mkForce 1000;

      systemd.services.grafana.serviceConfig.ImportCredential = [
        "grafana-secret-key"
        "grafana-sso-client-secret"
      ];

      services.caddy = {
        enable = true;
        inherit user;
        group = user;
        dataDir = caddyDir;
        enableReload = false;
        globalConfig = ''
          admin off
          # No port 80 here, and nothing to trust: the proxy checks no certificate either.
          auto_https disable_redirects
          skip_install_trust
          servers {
            protocols h1 h2
            # So Grafana sees the client's address, which the proxy puts in X-Forwarded-For.
            trusted_proxies static ${proxy}/32
          }
        '';
        # A certificate of its own CA, for the name the proxy connects with.
        virtualHosts."https://grafana.${domain}:${toString port}".extraConfig = ''
          bind ${address}
          tls internal {
            protocols tls1.3
            curves x25519mlkem768
          }

          reverse_proxy 127.0.0.1:3000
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
