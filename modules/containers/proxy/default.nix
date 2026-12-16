# Caddy in a container, with HTTP and HTTPS on an address of its own on the host's network. It
# proxies names under the host's domain, with the wildcard certificate the host hands over.
{ config, lib, ... }:
let
  domain = config.networking.domain;
  technitium = config.containers.technitium.localAddress;
  pocketId = config.containers.pocket-id.localAddress;
  grafana = config.containers.grafana.localAddress;
  dataDir = "/var/lib/proxy";
  certificateDir = "${dataDir}/tls";
  certificate = "${certificateDir}/certificate.pem";
  # The web interface passes its session token and logins in the query. For the error log too,
  # which logs the request that failed.
  logFormat = ''
    output stderr
    format filter {
      wrap json
      # Also the one-time login and signup tokens, which are in the path. The authorization code
      # is in the query of the sign-in redirects.
      request>uri multi_regexp {
        regexp "([?&](?:token|user|pass|newPass|totp|code))=[^&]*" "$1=REDACTED"
        regexp "^/(lc|st)/[^?]*" "/$1/REDACTED"
      }
    }
  '';
in
{
  imports = [
    ../framework
    ./certificate.nix
  ];

  containers.proxy = {
    localAddress = "10.233.0.3";
    uid = 3001;
    inherit dataDir;
    lan.hostNumber = 101;
    lan.ports = [
      { port = 80; }
      { port = 443; }
    ];

    config = {
      # Only the web interfaces the names forward to, and Pocket ID.
      containerFirewall.extraOutputRules = ''
        ip daddr ${technitium} tcp dport 53443 accept
        ip daddr ${pocketId} tcp dport 8443 accept
        ip daddr ${grafana} tcp dport 8443 accept
      '';
      # Technitium and Grafana fetch id.<domain>'s sign-in endpoints through here, the name resolving to this address.
      containerFirewall.allowFrom.technitium = [ 443 ];
      containerFirewall.allowFrom.grafana = [ 443 ];
      networking.firewall.allowedTCPPorts = [
        80
        443
      ];

      services.caddy = {
        enable = true;
        # The data directory belongs to the framework's user.
        user = "proxy";
        group = "proxy";
        # Without the admin API a reload can't work, so a new config restarts it.
        enableReload = false;
        # The global log, which nixpkgs sets to errors only.
        logFormat = "level ERROR\n" + logFormat;
        globalConfig = ''
          admin off
          servers {
            protocols h1 h2
          }
        '';
        # One site for the wildcard, so any other name under the domain gets no reply.
        virtualHosts."*.${domain}" = {
          inherit logFormat;
          extraConfig = ''
            tls ${certificate} ${certificate} {
              protocols tls1.3
              curves x25519mlkem768
            }

            header {
              # Only with the production CA, as a browser won't let the user click through HSTS
              # for an untrusted certificate.
              ${lib.optionalString (
                !config.certificate.staging
              ) "Strict-Transport-Security \"max-age=31536000\""}
              X-Content-Type-Options nosniff
              X-Frame-Options DENY
              ?Content-Security-Policy "frame-ancestors 'none'"
              Referrer-Policy no-referrer
              -Server
              defer
            }

            # Technitium and Grafana only fetch Pocket ID's sign-in configuration and keys, push
            # the sign-in request (Technitium) and exchange the code, so they can't use the proxy
            # for anything else.
            @oidcClient {
              remote_ip ${technitium} ${grafana}
              not {
                host id.${domain}
                path /.well-known/openid-configuration /.well-known/jwks.json /api/oidc/par /api/oidc/token /api/oidc/userinfo
              }
            }
            handle @oidcClient {
              abort
            }

            @technitium host technitium.${domain}
            handle @technitium {
              reverse_proxy https://${technitium}:53443 {
                # Its web interface only has a self-signed certificate.
                transport http {
                  tls_insecure_skip_verify
                  tls_curves x25519mlkem768
                }
              }
            }

            @pocketid host id.${domain}
            handle @pocketid {
              reverse_proxy https://${pocketId}:8443 {
                # Caddy sends an HTTPS upstream its own address as the Host by default.
                header_up Host {host}
                # Its Caddy only has a certificate of its own CA.
                transport http {
                  tls_insecure_skip_verify
                  tls_curves x25519mlkem768
                  tls_server_name id.${domain}
                }
              }
            }

            @grafana host grafana.${domain}
            handle @grafana {
              reverse_proxy https://${grafana}:8443 {
                # Caddy sends an HTTPS upstream its own address as the Host by default.
                header_up Host {host}
                # Its Caddy only has a certificate of its own CA.
                transport http {
                  tls_insecure_skip_verify
                  tls_curves x25519mlkem768
                  tls_server_name grafana.${domain}
                }
              }
            }

            handle {
              abort
            }
          '';
        };
      };

      # The home of the module's own caddy user, which this user replaces.
      users.users.proxy.home = "/var/lib/caddy";

      # Starts once the host has handed the certificate over.
      systemd.services.caddy.unitConfig.ConditionPathExists = certificate;
      systemd.services.caddy.serviceConfig = {
        # Only binding to 80 and 443. The package's unit also grants CAP_NET_ADMIN, for HTTP/3.
        AmbientCapabilities = [
          ""
          "CAP_NET_BIND_SERVICE"
        ];
        CapabilityBoundingSet = "CAP_NET_BIND_SERVICE";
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
      systemd.tmpfiles.rules = [ "d ${certificateDir} 0700 proxy proxy -" ];
      # Restarts Caddy for each new certificate. The directory is watched, as a file that doesn't
      # exist yet isn't.
      systemd.paths.caddy-certificate = {
        wantedBy = [ "multi-user.target" ];
        pathConfig.PathChanged = certificateDir;
      };
      systemd.services.caddy-certificate = {
        description = "Restart Caddy for a new certificate";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${config.systemd.package}/bin/systemctl restart caddy.service";
          # Root only to ask systemd over its socket, so no capabilities.
          CapabilityBoundingSet = "";
          NoNewPrivileges = true;
          ProtectSystem = "strict";
          ProtectHome = true;
          PrivateTmp = true;
          PrivateDevices = true;
          PrivateNetwork = true;
          RestrictAddressFamilies = "AF_UNIX";
          SystemCallArchitectures = "native";
          SystemCallFilter = "@system-service";
          MemoryDenyWriteExecute = true;
          LockPersonality = true;
          RestrictNamespaces = true;
          RestrictRealtime = true;
          RestrictSUIDSGID = true;
          ProtectKernelTunables = true;
          ProtectKernelModules = true;
          ProtectControlGroups = true;
        };
      };
    };
  };
}
