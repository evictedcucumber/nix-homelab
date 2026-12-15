# Creates Pocket ID's admin user, group and the Technitium client through its API on every
# start, so the only manual step is registering the admin's passkey. The client's secret is the
# sops secret, which Technitium gets too.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  user = config.networking.hostName;
  domain = config.networking.domain;
  group = "technitium_admins";
  client = "technitium";
  credentials = [
    "pocket-id-api-key"
    "technitium-sso-client-secret"
  ];

  # Without the admin user Pocket ID's /setup stays open, where the first visitor becomes admin.
  adminUser = "lifepod";

  provision = pkgs.writeShellApplication {
    name = "pocket-id-provision";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.jq
    ];
    text = ''
      export LC_ALL=C
      api=http://127.0.0.1:1411/api
      secret=$(< "$CREDENTIALS_DIRECTORY/technitium-sso-client-secret")
      # Pocket ID accepts only 16 or more printable ASCII characters, which a retry wouldn't fix.
      if ! [[ $secret =~ ^[[:print:]]{16,}$ ]]; then
        echo "The technitium-sso-client-secret secret must be 16 or more printable ASCII characters on one line." >&2
        exit 2
      fi

      tmp=$(mktemp -d)
      trap 'rm -rf -- "$tmp"' EXIT
      # In a file, so the key stays out of the process list, and the body can go in over stdin.
      printf 'X-API-Key: %s\n' "$(< "$CREDENTIALS_DIRECTORY/pocket-id-api-key")" > "$tmp/header"
      # -g, as the paths have brackets. Prints the reply, or returns non-zero unless it is a 2xx.
      call() {
        local method=$1 path=$2
        shift 2
        curl -gsS --fail-with-body --max-time 30 -X "$method" -H @"$tmp/header" -H 'Content-Type: application/json' "$@" "$api/$path"
      }

      # Pocket ID takes a few seconds to open its port.
      for _ in {1..60}; do
        call GET 'user-groups?pagination[limit]=1' -o /dev/null 2> /dev/null && break
        sleep 1
      done

      group=$(call GET 'user-groups?search=${group}&pagination[limit]=100' | jq -r '.data[] | select(.name == "${group}") | .id')
      if [ -z "$group" ]; then
        group=$(jq -n '{name: "${group}", friendlyName: "Technitium admins"}' | call POST user-groups --data @- | jq -r .id)
        echo "Created the ${group} group."
      fi

      user=$(call GET 'users?search=${adminUser}&pagination[limit]=100' | jq -r '.data[] | select(.username == "${adminUser}") | .id')
      if [ -z "$user" ]; then
        user=$(jq -n --arg email ${adminUser}@${domain} '{username: "${adminUser}", email: $email, firstName: "Homelab", lastName: "Admin", displayName: "${adminUser}", isAdmin: true}' | call POST users --data @- | jq -r .id)
        echo "Created the ${adminUser} user."
      fi
      # Added to what the user is in already, so groups given in the web interface stay.
      jq -n --argjson ids "$(call GET users/"$user"/groups | jq -c --arg group "$group" 'map(.id) + [$group] | unique')" '{userGroupIds: $ids}' | call PUT users/"$user"/user-groups --data @- > /dev/null

      # Only the group's members may sign in to it.
      body=$(jq -n '{
        name: "Technitium",
        callbackURLs: ["https://technitium.${domain}/sso/callback"],
        isPublic: false,
        pkceEnabled: true,
        isGroupRestricted: true
      }')
      if call GET oidc/clients/${client} -o /dev/null 2> /dev/null; then
        printf %s "$body" | call PUT oidc/clients/${client} --data @- > /dev/null
      else
        jq --arg id ${client} '. + {$id}' <<< "$body" | call POST oidc/clients --data @- > /dev/null
        echo "Created the ${client} client."
      fi
      jq -n --arg group "$group" '{userGroupIds: [$group]}' | call PUT oidc/clients/${client}/allowed-user-groups --data @- > /dev/null

      # The stored secrets can't be read back, so the sops secret is added and the others, which
      # may be older ones, are deleted. The client always has one if this fails in between.
      old=$(call GET oidc/clients/${client} | jq -r '.credentials.secrets[]?.id')
      jq -n --rawfile secret "$CREDENTIALS_DIRECTORY/technitium-sso-client-secret" '{secret: ($secret | sub("\n+$"; ""))}' | call POST oidc/clients/${client}/secrets --data @- > /dev/null
      while IFS= read -r id; do
        [ -z "$id" ] || call DELETE oidc/clients/${client}/secrets/"$id" > /dev/null
      done <<< "$old"
      echo "Set up the ${client} client."
    '';
  };

  # Run from the host with `nixos-container run pocket-id -- pocket-id-login-link`. As root in
  # the container, so it can read the key, and the link goes to the terminal only.
  loginLink = pkgs.writeShellApplication {
    name = "pocket-id-login-link";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.jq
    ];
    text = ''
      api=http://127.0.0.1:1411/api
      key=/run/credentials/@system/pocket-id-api-key
      call() {
        local method=$1 path=$2
        shift 2
        printf 'X-API-Key: %s\n' "$(< "$key")" | curl -gsS --fail-with-body --max-time 30 -X "$method" -H @- -H 'Content-Type: application/json' "$@" "$api/$path"
      }
      user=$(call GET 'users?search=${adminUser}&pagination[limit]=100' | jq -r '.data[] | select(.username == "${adminUser}") | .id')
      [ -n "$user" ] || { echo "The ${adminUser} user doesn't exist yet: Pocket ID is still starting." >&2; exit 1; }
      token=$(call POST users/"$user"/one-time-access-token --data '{}' | jq -r .token)
      echo "Open this within 15 minutes, once, to register a passkey for ${adminUser}:"
      echo "https://id.${domain}/lc/$token"
    '';
  };
in
{
  environment.systemPackages = [ loginLink ];

  systemd.services.pocket-id-provision = {
    description = "Set up Pocket ID's Technitium client";
    wantedBy = [ "pocket-id.service" ];
    # Stops and starts with Pocket ID, so every start applies it again.
    bindsTo = [ "pocket-id.service" ];
    after = [ "pocket-id.service" ];
    startLimitIntervalSec = 0;
    serviceConfig = {
      # Not oneshot, so a failing run that keeps retrying doesn't hold up the container's boot.
      Type = "exec";
      RemainAfterExit = true;
      User = user;
      ImportCredential = credentials;
      ExecStart = lib.getExe provision;
      # While Pocket ID is still starting. Exit 2 is a secret that can't be valid.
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
      ProtectProc = "invisible";
      ProcSubset = "pid";
      SystemCallArchitectures = "native";
      SystemCallFilter = "@system-service";
      # Only Pocket ID's own port.
      IPAddressDeny = "any";
      IPAddressAllow = "localhost";
    };
  };
}
