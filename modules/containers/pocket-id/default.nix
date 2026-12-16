# Pocket ID, the OpenID Connect provider for the web interfaces, in a container. The proxy
# forwards id.<domain> to a Caddy in the same container, which serves it over TLS. Pocket ID
# itself listens on loopback, and nothing leaves the container.
{ config, lib, ... }:
let
  domain = config.networking.domain;
  proxy = config.containers.proxy.localAddress;
  dataDir = "/var/lib/pocket-id";
  address = "10.233.0.4";
  port = 8443;
  # The framework names the container's user after the container, and the module's default
  # user is the same.
  user = "pocket-id";
  caddyDir = "${dataDir}/caddy";
in
{
  imports = [ ../framework ];

  containers.pocket-id = {
    localAddress = address;
    uid = 3002;
    inherit dataDir;
    credentials = [
      "pocket-id-encryption-key"
      "pocket-id-api-key"
      "technitium-sso-client-secret"
      "grafana-sso-client-secret"
    ];

    config = {
      imports = [ ./provision.nix ];

      # Only the proxy, which forwards id.<domain>.
      containerFirewall.allowFrom.proxy = [ port ];

      services.pocket-id = {
        enable = true;
        # Below the framework's 0700 directory, as the module sets its own directory to 0755.
        dataDir = "${dataDir}/data";
        settings = {
          APP_URL = "https://id.${domain}";
          # Only the Caddy and the provisioning unit reach its loopback address, so trusting every
          # proxy is trusting those. The module's option takes a boolean, not an address list.
          TRUST_PROXY = true;
          ALLOW_USER_SIGNUPS = "disabled";
          HOST = "127.0.0.1";
          # The address of its embedded actor runtime, which listens on every address otherwise.
          ACTORS_HOST = "127.0.0.1";
          ANALYTICS_DISABLED = true;
          VERSION_CHECK_DISABLED = true;
          # Otherwise it fetches the icon list from a CDN.
          ICON_LIBRARY_URL = "disabled";
        };
        # The module reads these through systemd-creds, which strips the trailing newline.
        credentials = {
          ENCRYPTION_KEY = "/run/credentials/@system/pocket-id-encryption-key";
          STATIC_API_KEY = "/run/credentials/@system/pocket-id-api-key";
        };
      };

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
            # So Pocket ID sees the client's address, which the proxy puts in X-Forwarded-For.
            trusted_proxies static ${proxy}/32
          }
        '';
        # A certificate of its own CA, for the name the proxy connects with.
        virtualHosts."https://id.${domain}:${toString port}".extraConfig = ''
          bind ${address}
          tls internal {
            protocols tls1.3
            curves x25519mlkem768
          }

          # The static API key is admin-equivalent and only the provisioning unit, which connects
          # to Pocket ID directly, may use it.
          @apiKey header X-API-Key *
          handle @apiKey {
            abort
          }

          reverse_proxy 127.0.0.1:1411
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
