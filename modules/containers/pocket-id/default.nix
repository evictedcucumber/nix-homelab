# Pocket ID, the OpenID Connect provider for the web interfaces, in a container. The proxy
# forwards id.<domain> to a Caddy in the same container, which serves it over TLS. Pocket ID
# itself listens on loopback, and nothing leaves the container.
{ config, ... }:
let
  domain = config.networking.domain;
  proxy = config.containers.proxy.localAddress;
  dataDir = "/var/lib/pocket-id";
  address = "10.233.0.4";
  port = 8443;
  # The framework names the container's user after the container, and the module's default
  # user is the same.
  user = "pocket-id";
in
{
  imports = [ ../framework ];

  containers.pocket-id = {
    localAddress = address;
    uid = 3002;
    inherit dataDir;
    dataSubdirs = [
      "data"
      "caddy"
    ];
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

      tlsFront = {
        enable = true;
        serverName = "id.${domain}";
        inherit port user;
        bindAddress = address;
        upstream = "127.0.0.1:1411";
        dataDir = "${dataDir}/caddy";
        trustedProxy = proxy;
        # The static API key is admin-equivalent and only the provisioning unit, which connects
        # to Pocket ID directly, may use it.
        extraSiteConfig = ''
          @apiKey header X-API-Key *
          handle @apiKey {
            abort
          }
        '';
      };
    };
  };
}
