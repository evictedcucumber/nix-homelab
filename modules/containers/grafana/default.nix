# Grafana in a container, for the dashboards over the metrics in Prometheus. The proxy forwards
# grafana.<domain> to a Caddy in the same container, which serves it over TLS. Grafana itself
# listens on loopback. Sign-in is only through Pocket ID: there is no local admin, so no password.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  domain = config.networking.domain;
  proxy = config.containers.proxy.localAddress;
  prometheus = config.containers.prometheus.localAddress;
  dataDir = "/var/lib/grafana";
  address = "10.233.0.6";
  port = 8443;
  # The framework names the container's user after the container, and the module's is the same.
  user = "grafana";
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
    dataSubdirs = [ "caddy" ];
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
        # Grafana 13 doesn't bundle it, and it can't download plugins.
        declarativePlugins = [ pkgs.grafanaPlugins.prometheus ];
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
              options.path = pkgs.linkFarm "grafana-dashboards" (
                lib.mapAttrsToList
                  (name: dashboard: {
                    name = "${name}.json";
                    path = pkgs.writeText "${name}.json" (builtins.toJSON dashboard);
                  })
                  (
                    import ./dashboards.nix {
                      inherit lib;
                      containers = lib.attrNames config.containers;
                    }
                  )
              );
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

      tlsFront = {
        enable = true;
        serverName = "grafana.${domain}";
        inherit port user;
        bindAddress = address;
        upstream = "127.0.0.1:3000";
        dataDir = "${dataDir}/caddy";
        trustedProxy = proxy;
      };
    };
  };
}
