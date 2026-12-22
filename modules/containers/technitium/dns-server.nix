# Technitium DNS Server, its web interface and its settings inside the container.
{
  config,
  lib,
  pkgs,
  upstreams,
  recursionSources,
  nonPublic,
  records,
  dataDir,
  ...
}:
let
  cfg = config.services.technitium-dns-server;
  # The framework names the container's user after the container.
  user = config.networking.hostName;
  credential = "technitium-admin-password";
  # The password with its trailing newline stripped, readable by the service user only.
  password = "/run/technitium-dns-server/password";
  ssoCredential = "technitium-sso-client-secret";
  ssoSecret = "/run/technitium-dns-server/sso-secret";
  adminUser = "lifepod";
  # The zone for the host's domain. Created once, and its A records are made to match `records`.
  zone = config.networking.domain;

  # Applied on every start, so this is the source of truth for what the web interface shows.
  settings = {
    forwarders = lib.concatMapStringsSep "," (u: "${u.name} (${u.address})") upstreams;
    forwarderProtocol = "Tls";
    dnssecValidation = true;
    # Not an open resolver: only the LAN and the containers get recursion.
    recursion = "UseSpecifiedNetworkACL";
    recursionNetworkACL = lib.concatStringsSep "," recursionSources;
    enableBlocking = true;
    # Refreshed every 24 hours, the default.
    blockListUrls = lib.concatStringsSep "," [
      "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/ultimate-onlydomains.txt"
      "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/tif-onlydomains.txt"
      "https://cdn.jsdelivr.net/gh/hagezi/nrd@latest/domains/nrd7.txt"
      "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/dyndns-onlydomains.txt"
      "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/hoster-onlydomains.txt"
      "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/nosafesearch-onlydomains.txt"
    ];
    dnsServerEnableCheckForUpdate = false;
    loggingType = "Console";
    enableDnsOverTls = true;
    dnsOverTlsPort = 853;
    enableDnsOverHttps = true;
    dnsOverHttpsPort = 443;
    enableDnsOverHttp = false;
    enableDnsOverHttp3 = false;
    enableDnsOverQuic = false;
  };

  # The web interface, which is only reached through the proxy. Set before the rest, because its
  # old ports (80 and 443) are the ones DNS over HTTPS needs.
  webSettings = {
    webServiceHttpPort = 5380;
    webServiceTlsPort = 53443;
    webServiceEnableTls = true;
    webServiceUseSelfSignedTlsCertificate = true;
    webServiceHttpToTlsRedirect = true;
  };

  # The host writes the file after Let's Encrypt has issued the certificate.
  certificateFile = "${dataDir}/dns-tls.pfx";
  certificateSettings = {
    dnsTlsCertificatePath = certificateFile;
    dnsTlsCertificatePassword = "";
  };

  settingValue = v: if lib.isBool v then lib.boolToString v else toString v;
  settingArgs =
    attrs:
    lib.concatStringsSep " " (
      lib.mapAttrsToList (
        name: v: "--data-urlencode ${lib.escapeShellArg "${name}=${settingValue v}"}"
      ) attrs
    );

  applySettings = pkgs.writeShellApplication {
    name = "technitium-apply-settings";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.gnugrep
      pkgs.jq
    ];
    text = ''
      # -k because the certificate is self-signed, and this stays inside the container.
      request() { curl -ksS --max-time 30 "$@"; }
      # Quiet, as the server isn't up for the first attempts.
      probe() { request --fail -o /dev/null "$1" 2> /dev/null; }

      # An existing server's web interface may still be on 443, because the environment only
      # applies on the first start. --fail skips DNS over HTTPS answering there.
      port=
      for _ in {1..60}; do
        for candidate in ${toString webSettings.webServiceTlsPort} 443; do
          if probe "https://127.0.0.1:$candidate/"; then
            port=$candidate
            break 2
          fi
        done
        sleep 1
      done
      if [ -z "$port" ]; then
        echo "The web interface answered on neither port in 60 seconds." >&2
        exit 1
      fi
      api=https://127.0.0.1:$port/api

      password=$(< ${password})
      token=
      # Sets $token, or leaves it empty with the server's reply in $login_reply.
      login() {
        login_reply=$(printf %s "$password" | request --data-urlencode "user=$1" --data-urlencode pass@- "$api/user/login") || true
        token=$(jq -r 'select(.status == "ok") | .token' <<< "$login_reply" || true)
      }
      # Only the server saying so is a wrong login, anything else is retried.
      rejected() { jq -e '.status == "error"' <<< "$login_reply" > /dev/null 2>&1; }
      # The token goes in over stdin, so it stays out of the process list.
      authorized() { printf 'Authorization: Bearer %s\n' "$token" | request -H @- "$@"; }
      # The server's reason for a reply that isn't ok.
      reason() { jq -r '"\(.status // "no valid reply")\(if .errorMessage then ": " + .errorMessage else "" end)"' <<< "$1" 2> /dev/null || echo "no valid reply"; }
      # Calls an API path with curl's other arguments. Prints the reply, or returns 1 unless the
      # server answers ok.
      try() {
        local path=$1 reply
        shift
        reply=$(authorized "$@" "$api/$path") || true
        if ! jq -e '.status == "ok"' <<< "$reply" > /dev/null 2>&1; then
          echo "$path failed: $(reason "$reply")." >&2
          return 1
        fi
        printf '%s\n' "$reply"
      }
      call() { try "$@" > /dev/null || exit 1; }
      trap '[ -z "$token" ] || authorized -o /dev/null "$api/user/logout" || true' EXIT

      login ${adminUser}
      # The server creates its user as admin on the first start, so it is renamed once.
      if [ -z "$token" ] && rejected; then
        login admin
        if [ -n "$token" ]; then
          call admin/users/set --data-urlencode user=admin --data-urlencode newUser=${adminUser}
          authorized -o /dev/null "$api/user/logout" || true
          echo "Renamed the admin user to ${adminUser}."
          login ${adminUser}
        fi
      fi
      if [ -z "$token" ]; then
        echo "Login as ${adminUser} failed: $(reason "$login_reply")." >&2
        if rejected; then
          echo "If the password is wrong, the ${credential} secret must be the one the server already has, which it doesn't reset." >&2
          exit 2
        fi
        exit 1
      fi

      call settings/set ${settingArgs webSettings}
      # It moves to its new ports a few seconds after the reply, and only then is 443 free.
      if ! request --fail --retry 60 --retry-delay 1 --retry-connrefused -o /dev/null https://127.0.0.1:${toString webSettings.webServiceTlsPort}/; then
        echo "The web interface didn't come up on port ${toString webSettings.webServiceTlsPort}." >&2
        exit 1
      fi
      api=https://127.0.0.1:${toString webSettings.webServiceTlsPort}/api
      # The DNS certificate goes in with the settings if the host has already written it. If the
      # server rejects it, the settings go without it. Otherwise it is set after the zone.
      certificate_set=false
      # Returned after the zone is applied: 2 for a rejected certificate, which a retry wouldn't fix.
      status=0
      if [ -e ${certificateFile} ]; then
        reply=$(authorized ${settingArgs (settings // certificateSettings)} "$api/settings/set") || true
        if jq -e '.status == "ok"' <<< "$reply" > /dev/null 2>&1; then
          certificate_set=true
          echo "Applied the settings and the DNS certificate."
        elif jq -e '.status == "error"' <<< "$reply" > /dev/null 2>&1; then
          echo "The DNS certificate was rejected: $(reason "$reply"). Trying the settings without it." >&2
          certificate_set=rejected
          status=2
          call settings/set ${settingArgs settings}
          echo "Applied the settings without the DNS certificate."
        else
          echo "settings/set failed: $(reason "$reply")." >&2
          exit 1
        fi
      else
        call settings/set ${settingArgs settings}
        echo "Applied the settings."
      fi

      # Nothing is exempt from blocking, so this empties the list the web interface may have.
      call allowed/flush
      echo "Cleared the allowed domains."

      zone_arg=(--data-urlencode zone=${lib.escapeShellArg zone})
      zones=$(try zones/list)
      if ! jq -e --arg zone ${lib.escapeShellArg zone} '.response.zones | any(.name == $zone)' <<< "$zones" > /dev/null; then
        call zones/create "''${zone_arg[@]}" --data-urlencode type=Primary
      fi
      # "name address" lines.
      wanted=${
        lib.escapeShellArg (
          lib.concatStringsSep "\n" (lib.mapAttrsToList (name: address: "${name}.${zone} ${address}") records)
        )
      }
      current=$(try zones/records/get "''${zone_arg[@]}" --data-urlencode domain=${lib.escapeShellArg zone} --data-urlencode listZone=true | jq -r '.response.records[] | select(.type == "A") | "\(.name) \(.rData.ipAddress)"')
      while read -r name address; do
        if [ -n "$name" ] && ! grep -qxF "$name $address" <<< "$wanted"; then
          call zones/records/delete "''${zone_arg[@]}" --data-urlencode "domain=$name" --data-urlencode type=A --data-urlencode "ipAddress=$address"
        fi
      done <<< "$current"
      while read -r name address; do
        if [ -n "$name" ] && ! grep -qxF "$name $address" <<< "$current"; then
          call zones/records/add "''${zone_arg[@]}" --data-urlencode "domain=$name" --data-urlencode type=A --data-urlencode "ipAddress=$address"
        fi
      done <<< "$wanted"
      echo "Made the ${zone} zone match its ${toString (lib.length (lib.attrNames records))} records."

      # Sign-in through Pocket ID, in addition to the password, which stays the way the admin user logs in.
      # The scopes include groups, which the defaults lack, and the map gives that group's members
      # the Administrators group.
      call admin/sso/set \
        --data-urlencode ssoEnabled=true \
        --data-urlencode ssoAuthority=https://id.${zone} \
        --data-urlencode ssoClientId=technitium \
        --data-urlencode ssoClientSecret@${ssoSecret} \
        --data-urlencode 'ssoScopes=openid|profile|email|groups' \
        --data-urlencode ssoAllowSignup=true \
        --data-urlencode ssoAllowSignupOnlyForMappedUsers=true \
        --data-urlencode 'ssoGroupMap=technitium_admins|Administrators'
      echo "Applied the single sign-on settings."
      # A change restarts the web interface a couple of seconds after the reply.
      sleep 5
      if ! request --fail --retry 60 --retry-delay 1 --retry-connrefused -o /dev/null https://127.0.0.1:${toString webSettings.webServiceTlsPort}/; then
        echo "The web interface didn't come back up." >&2
        exit 1
      fi

      # A path to a file that isn't there yet would fail the call, so the first time it waits for
      # the host. After that the server reloads the file whenever it changes.
      if [ "$certificate_set" = false ]; then
        until [ -e ${certificateFile} ]; do
          echo "Waiting for the DNS certificate, which the host writes once it has issued one."
          sleep 30
        done
        # Logs in again, as waiting can outlast the session.
        login ${adminUser}
        reply=$(authorized ${settingArgs certificateSettings} "$api/settings/set") || true
        if ! jq -e '.status == "ok"' <<< "$reply" > /dev/null 2>&1; then
          echo "The DNS certificate failed: $(reason "$reply")." >&2
          # A file the server rejects stays rejected, so a retry wouldn't fix it.
          if jq -e '.status == "error"' <<< "$reply" > /dev/null 2>&1; then
            exit 2
          fi
          exit 1
        fi
        echo "Applied the DNS certificate."
      fi
      exit "$status"
    '';
  };
in
{
  services.technitium-dns-server = {
    enable = true;
    openFirewall = true;
    firewallTCPPorts = [
      53
      853
      443
    ];
    firewallUDPPorts = [ 53 ];
  };

  # Only the forwarders over TLS, and the blocklist downloads. The host forwards these too.
  containerFirewall.extraOutputRules = ''
    ip daddr { ${lib.concatMapStringsSep ", " (u: u.address) upstreams} } tcp dport 853 accept
    ip daddr != { ${nonPublic} } tcp dport 443 accept
  '';

  systemd.services.technitium-dns-server = {
    # Read only on the first start, when there is no config yet. The settings unit sets the rest.
    # The web service settings are here too, so the settings unit restarts the web service only
    # when they change later.
    environment = {
      DNS_SERVER_WEB_SERVICE_HTTP_PORT = toString webSettings.webServiceHttpPort;
      DNS_SERVER_WEB_SERVICE_HTTPS_PORT = toString webSettings.webServiceTlsPort;
      DNS_SERVER_WEB_SERVICE_ENABLE_HTTPS = settingValue webSettings.webServiceEnableTls;
      DNS_SERVER_WEB_SERVICE_USE_SELF_SIGNED_CERT = settingValue webSettings.webServiceUseSelfSignedTlsCertificate;
      DNS_SERVER_WEB_SERVICE_HTTP_TO_TLS_REDIRECT = settingValue webSettings.webServiceHttpToTlsRedirect;
      # For every TLS connection it makes or accepts, upstream and from clients alike.
      OPENSSL_CONF = "${../../nixos/openssl-pq.cnf}";
    };
    serviceConfig = {
      # The data directory belongs to the container's UID 1000, which a dynamic user isn't.
      DynamicUser = lib.mkForce false;
      User = user;
      Group = user;
      # Keeps the framework's mode, as systemd would reset it to 0755 and the directory has the
      # certificate's private key.
      StateDirectoryMode = "0700";
      RuntimeDirectory = "technitium-dns-server";
      RuntimeDirectoryMode = "0700";
      # The blocklists take about 0.8 GB, and 1.5 GB while their daily update reloads them.
      # .NET sizes its heap to this, so it doesn't grow into the host's memory.
      MemoryMax = "2.5G";
      # A deny list, as .NET's JIT and runtime need more than @system-service.
      SystemCallArchitectures = "native";
      SystemCallFilter = "~@clock @cpu-emulation @debug @module @mount @obsolete @privileged @raw-io @reboot @swap";
      SystemCallErrorNumber = "EPERM";
      ProtectProc = "invisible";
      UMask = "0077";
      # The host passes it in as a system credential, which stays out of the Nix store.
      ImportCredential = [
        credential
        ssoCredential
      ];
      # The nixpkgs command. The password is only read on the first start, and any later one
      # is set in the web interface.
      ExecStart = lib.mkForce (
        pkgs.writeShellScript "technitium-dns-server-start" ''
          set -eu
          # Copies a secret with its trailing newline stripped, as editors and echo add one.
          # Without a readable password the server falls back to "admin", so stop instead.
          strip() {
            content=$(cat "$CREDENTIALS_DIRECTORY/$1"; echo x)
            content=''${content%x}
            content=''${content%$'\n'}
            if [ -z "$content" ] || [[ $content == *$'\n'* ]]; then
              echo "The $1 secret must be a non-empty value on one line." >&2
              exit 1
            fi
            printf %s "$content" > "$2"
          }
          strip ${credential} ${password}
          strip ${ssoCredential} ${ssoSecret}
          export DNS_SERVER_ADMIN_PASSWORD_FILE=${password}
          exec ${lib.getExe cfg.package} "$STATE_DIRECTORY"
        ''
      );
    };
  };

  systemd.services.technitium-dns-server-settings = {
    description = "Apply the Technitium DNS Server settings";
    wantedBy = [ "technitium-dns-server.service" ];
    # Stops and starts with the server, so every start applies them again.
    bindsTo = [ "technitium-dns-server.service" ];
    after = [ "technitium-dns-server.service" ];
    startLimitIntervalSec = 0;
    serviceConfig = {
      # Not oneshot: a failing run that keeps retrying would keep the start job pending and hold up
      # the container's boot, and the host only routes to it after boot. It stays "exited" once
      # the settings are applied.
      Type = "exec";
      RemainAfterExit = true;
      User = user;
      ExecStart = lib.getExe applySettings;
      # While the server is still starting. Exit 2 is a wrong password, where retrying risks
      # locking the account out, or a rejected certificate.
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
