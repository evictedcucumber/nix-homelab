# Nginx Proxy Manager's default site and proxy hosts, applied through its API on every start.
{
  config,
  lib,
  pkgs,
  dataDir,
  ...
}:
let
  # The framework names the container's user after the container.
  user = config.networking.hostName;
  credential = "nginx-proxy-manager-admin-password";
  email = "lifepod@${config.networking.domain}";
  domain = config.networking.domain;

  # The certificate the host hands over, which the proxy hosts use once it is there.
  certificateDir = "${dataDir}/tls";
  certificateName = "*.${domain}";

  # Others made in the web interface are left alone.
  proxyHosts = {
    "technitium.${domain}" = {
      scheme = "https";
      host = "10.233.0.2";
      port = 53443;
    };
    "nginx.${domain}" = {
      scheme = "http";
      host = "127.0.0.1";
      port = 81;
    };
  };

  applySettings = pkgs.writeShellApplication {
    name = "nginx-proxy-manager-apply-settings";
    runtimeInputs = [
      pkgs.curl
      pkgs.jq
    ];
    text = ''
      api=http://127.0.0.1:81/api
      request() { curl -sS --max-time 30 "$@"; }

      request --retry 60 --retry-delay 1 --retry-connrefused -o /dev/null "$api/"

      # The password goes in over stdin, so it stays out of the process list. One trailing
      # newline is stripped, as the module does.
      login_reply=$(
        jq -Rs --arg identity ${lib.escapeShellArg email} '{identity: $identity, secret: rtrimstr("\n")}' "$CREDENTIALS_DIRECTORY/${credential}" |
          request -H 'Content-Type: application/json' --data-binary @- "$api/tokens"
      ) || true
      token=$(jq -r '.token // empty' <<< "$login_reply" || true)
      if [ -z "$token" ]; then
        echo "Login as ${email} failed: $(jq -r '.error.message // "no valid reply"' <<< "$login_reply" || true)." >&2
        # Only the server saying so is a wrong login, anything else is retried.
        if jq -e '.error.code == 401' <<< "$login_reply" > /dev/null 2>&1; then
          echo "The ${credential} secret must be the password the server already has, which it doesn't reset." >&2
          exit 2
        fi
        exit 1
      fi

      # The token goes in over stdin too. Prints the reply, and exits unless the status is 2xx.
      send() {
        local method=$1 path=$2
        shift 2
        local reply status
        reply=$(printf 'Authorization: Bearer %s\n' "$token" | request -X "$method" -H @- -w '\n%{http_code}' "$@" "$api/$path")
        status=''${reply##*$'\n'}
        reply=''${reply%$'\n'*}
        if [[ $status != 2* ]]; then
          echo "$method $path failed with $status: $(jq -r '.error.message // "no valid reply"' <<< "$reply" || true)." >&2
          exit 1
        fi
        printf '%s\n' "$reply"
      }
      call() {
        local method=$1 path=$2 body=''${3-}
        if [ -n "$body" ]; then
          send "$method" "$path" -H 'Content-Type: application/json' --data-binary "$body"
        else
          send "$method" "$path"
        fi
      }

      call PUT settings/default-site '{"value":"444","meta":{}}' > /dev/null
      echo "Set the default site to 444."

      # Uploads the certificate again on every run, so a renewal reaches the one it made, which
      # has the fixed name. Until the host has handed one over, the proxy hosts stay on HTTP.
      certificate_id=0
      if [ -e ${certificateDir}/fullchain.pem ] && [ -e ${certificateDir}/privkey.pem ]; then
        certificate_id=$(call GET nginx/certificates | jq -r --arg name ${lib.escapeShellArg certificateName} 'map(select(.provider == "other" and .nice_name == $name)) | .[0].id // empty')
        if [ -z "$certificate_id" ]; then
          certificate_id=$(call POST nginx/certificates "$(jq -nc --arg name ${lib.escapeShellArg certificateName} '{provider: "other", nice_name: $name}')" | jq -r .id)
          echo "Created the certificate $certificate_id."
        fi
        # The reply echoes the files, so it goes nowhere.
        send POST "nginx/certificates/$certificate_id/upload" \
          -F certificate=@${certificateDir}/fullchain.pem -F certificate_key=@${certificateDir}/privkey.pem > /dev/null
        echo "Uploaded the certificate to $certificate_id."
      else
        echo "No certificate from the host yet."
      fi

      hosts=$(call GET nginx/proxy-hosts)
      # Creates the proxy host for a name, or updates the one that already has it.
      apply_host() {
        local name=$1 scheme=$2 host=$3 port=$4 body id
        body=$(jq -nc --arg name "$name" --arg scheme "$scheme" --arg host "$host" --argjson port "$port" --argjson certificate "$certificate_id" \
          '{domain_names: [$name], forward_scheme: $scheme, forward_host: $host, forward_port: $port, certificate_id: $certificate, ssl_forced: ($certificate > 0), http2_support: ($certificate > 0), enabled: true}')
        id=$(jq -r --arg name "$name" 'map(select(.domain_names | index($name))) | .[0].id // empty' <<< "$hosts")
        if [ -n "$id" ]; then
          call PUT "nginx/proxy-hosts/$id" "$body" > /dev/null
          echo "Updated the proxy host for $name."
        else
          call POST nginx/proxy-hosts "$body" > /dev/null
          echo "Created the proxy host for $name."
        fi
      }
      ${lib.concatStringsSep "\n" (
        lib.mapAttrsToList (
          name: h:
          "apply_host ${
            lib.escapeShellArgs [
              name
              h.scheme
              h.host
              (toString h.port)
            ]
          }"
        ) proxyHosts
      )}
    '';
  };
in
{
  # Only the dashboard, which technitium.<domain> forwards to.
  containerFirewall.extraOutputRules = "ip daddr 10.233.0.2 tcp dport 53443 accept";

  # Applies the settings again when the host writes the certificate. The directory, as a file
  # that doesn't exist yet isn't watched. The settings unit stays active, so a service restarts it.
  systemd.tmpfiles.rules = [ "d ${certificateDir} 0700 ${user} ${user} -" ];
  systemd.paths.nginx-proxy-manager-certificate = {
    wantedBy = [ "multi-user.target" ];
    pathConfig.PathChanged = certificateDir;
  };
  systemd.services.nginx-proxy-manager-certificate = {
    description = "Apply the Nginx Proxy Manager settings again for a new certificate";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${config.systemd.package}/bin/systemctl restart nginx-proxy-manager-settings.service";
    };
  };

  systemd.services.nginx-proxy-manager-settings = {
    description = "Apply the Nginx Proxy Manager settings";
    wantedBy = [ "nginx-proxy-manager.service" ];
    # Stops and starts with the app, so every start applies them again.
    bindsTo = [ "nginx-proxy-manager.service" ];
    after = [ "nginx-proxy-manager.service" ];
    startLimitIntervalSec = 0;
    serviceConfig = {
      Type = "exec";
      RemainAfterExit = true;
      User = user;
      ImportCredential = credential;
      ExecStart = lib.getExe applySettings;
      # While the app is still starting. Exit 2 is a wrong password.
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
