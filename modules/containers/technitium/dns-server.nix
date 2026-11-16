# Technitium DNS Server, its web interface and its settings inside the container.
{
  config,
  lib,
  pkgs,
  upstreams,
  ...
}:
let
  cfg = config.services.technitium-dns-server;
  user = "technitium";
  credential = "technitium-admin-password";

  # Applied on every start, so this is the source of truth for what the web interface shows.
  settings = {
    forwarders = lib.concatMapStringsSep "," (u: "${u.name} (${u.address})") upstreams;
    forwarderProtocol = "Tls";
    dnssecValidation = true;
    # The default, but clients' queries are only forwarded for private networks.
    recursion = "AllowOnlyForPrivateNetworks";
    enableBlocking = false;
    dnsServerEnableCheckForUpdate = false;
    loggingType = "Console";
    webServiceHttpPort = 80;
    webServiceTlsPort = 443;
    webServiceEnableTls = true;
    webServiceUseSelfSignedTlsCertificate = true;
    webServiceHttpToTlsRedirect = true;
    # Clients only use plain DNS.
    enableDnsOverHttp = false;
    enableDnsOverTls = false;
    enableDnsOverHttps = false;
    enableDnsOverHttp3 = false;
    enableDnsOverQuic = false;
  };

  settingValue = v: if lib.isBool v then lib.boolToString v else toString v;

  applySettings = pkgs.writeShellApplication {
    name = "technitium-apply-settings";
    runtimeInputs = [
      pkgs.curl
      pkgs.jq
    ];
    text = ''
      api=https://127.0.0.1/api
      # -k because the certificate is self-signed, and this stays inside the container.
      request() { curl -ksS --max-time 30 "$@"; }

      request --retry 60 --retry-delay 1 --retry-connrefused -o /dev/null https://127.0.0.1/

      password=$(< "$CREDENTIALS_DIRECTORY/${credential}")
      login=$(printf %s "$password" | request --data-urlencode user=admin --data-urlencode pass@- "$api/user/login") || true
      token=$(jq -r 'select(.status == "ok") | .token' <<< "$login" || true)
      if [ -z "$token" ]; then
        echo "Login as admin failed: $(jq -r '.errorMessage // "no valid reply"' <<< "$login" || true)." >&2
        # Only the server saying so is a wrong password, anything else is retried.
        if jq -e '.status == "error"' <<< "$login" > /dev/null 2>&1; then
          echo "The ${credential} secret must be the admin password the server already has, which it doesn't reset." >&2
          exit 2
        fi
        exit 1
      fi
      # The token goes in over stdin, so it stays out of the process list.
      authorized() { printf 'Authorization: Bearer %s\n' "$token" | request -H @- "$@"; }
      trap 'authorized -o /dev/null "$api/user/logout" || true' EXIT

      reply=$(authorized ${
        lib.concatStringsSep " " (
          lib.mapAttrsToList (
            name: v: "--data-urlencode ${lib.escapeShellArg "${name}=${settingValue v}"}"
          ) settings
        )
      } "$api/settings/set")

      if ! jq -e '.status == "ok"' <<< "$reply" > /dev/null; then
        echo "Applying the settings failed: $(jq -r '.errorMessage // "no valid reply"' <<< "$reply")." >&2
        exit 1
      fi
      echo "Applied the settings."
    '';
  };
in
{
  services.technitium-dns-server = {
    enable = true;
    openFirewall = true;
    firewallTCPPorts = [
      53
      80
      443
    ];
    firewallUDPPorts = [ 53 ];
  };

  # Only the forwarders, over TLS. The host forwards these too.
  containerFirewall.extraOutputRules = ''
    ip daddr { ${lib.concatMapStringsSep ", " (u: u.address) upstreams} } tcp dport 853 accept
  '';

  systemd.services.technitium-dns-server = {
    # Only read on the first start, when there is no config yet. The settings unit sets the rest.
    # Settings that restart the web service (a few seconds after the reply) are set here too,
    # so that the unit only restarts it when they have been changed since.
    environment = {
      DNS_SERVER_WEB_SERVICE_HTTP_PORT = toString settings.webServiceHttpPort;
      DNS_SERVER_WEB_SERVICE_HTTPS_PORT = toString settings.webServiceTlsPort;
      DNS_SERVER_WEB_SERVICE_ENABLE_HTTPS = "true";
      DNS_SERVER_WEB_SERVICE_USE_SELF_SIGNED_CERT = "true";
      DNS_SERVER_WEB_SERVICE_HTTP_TO_TLS_REDIRECT = "true";
    };
    serviceConfig = {
      # The data directory belongs to the container's UID 1000, which a dynamic user isn't.
      DynamicUser = lib.mkForce false;
      User = user;
      Group = user;
      # Keeps the framework's mode, as systemd would reset it to 0755 and the directory has the
      # certificate's private key.
      StateDirectoryMode = "0700";
      # The host passes it in as a system credential, which stays out of the Nix store.
      ImportCredential = credential;
      # The nixpkgs command. The password is only read on the first start, and any later one
      # is set in the web interface.
      ExecStart = lib.mkForce (
        pkgs.writeShellScript "technitium-dns-server-start" ''
          set -eu
          file=$CREDENTIALS_DIRECTORY/${credential}
          # Without a readable password the server falls back to "admin", so stop instead.
          # One line only, so the server and the settings unit read the same password.
          if [ ! -s "$file" ] || [ "$(wc -l < "$file")" -gt 0 ]; then
            echo "The ${credential} secret must be a non-empty password without newlines." >&2
            exit 1
          fi
          export DNS_SERVER_ADMIN_PASSWORD_FILE=$file
          exec ${lib.getExe cfg.package} "$STATE_DIRECTORY"
        ''
      );
    };
  };

  systemd.services.technitium-dns-server-settings = {
    description = "Apply the Technitium DNS Server settings";
    wantedBy = [ "technitium-dns-server.service" ];
    # Stops and starts with the server, so every start applies them again. As a oneshot a failing
    # run would hold up the container's boot, and the host only routes to it after boot.
    bindsTo = [ "technitium-dns-server.service" ];
    after = [ "technitium-dns-server.service" ];
    startLimitIntervalSec = 0;
    serviceConfig = {
      # Exec, so a failure that keeps retrying doesn't keep the start job pending. It stays
      # "exited" once the settings are applied.
      Type = "exec";
      RemainAfterExit = true;
      User = user;
      ImportCredential = credential;
      ExecStart = lib.getExe applySettings;
      # While the server is still starting. Exit 2 is a wrong password, which retrying would
      # only get the network locked out for.
      Restart = "on-failure";
      RestartSec = 10;
      RestartPreventExitStatus = 2;
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      PrivateDevices = true;
      RestrictAddressFamilies = "AF_INET AF_INET6 AF_UNIX";
      CapabilityBoundingSet = "";
      AmbientCapabilities = "";
      LockPersonality = true;
      RestrictNamespaces = true;
      RestrictRealtime = true;
      RestrictSUIDSGID = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectControlGroups = true;
    };
  };
}
