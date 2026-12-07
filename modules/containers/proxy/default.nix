# Caddy in a container, with HTTP and HTTPS on an address of its own on the host's network. It
# proxies names under the host's domain, with the wildcard certificate the host hands over. HSTS
# is sent only with the production CA, as a browser refuses to click through it for an untrusted one.
{ config, lib, ... }:
let
  domain = config.networking.domain;
  technitium = config.containers.technitium.localAddress;
  dataDir = "/var/lib/proxy";
  # The key and the chain in one file, so a renewal replaces both at once.
  certificateDir = "${dataDir}/tls";
  certificate = "${certificateDir}/certificate.pem";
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
      # Only the dashboard, which technitium.<domain> forwards to.
      containerFirewall.extraOutputRules = "ip daddr ${technitium} tcp dport 53443 accept";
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
        globalConfig = ''
          admin off
          servers {
            protocols h1 h2
          }
        '';
        # One site for the wildcard, so any other name under the domain gets no reply.
        virtualHosts."*.${domain}" = {
          # The dashboard passes its session token and logins in the query.
          logFormat = ''
            output stderr
            format filter {
              wrap json
              request>uri query {
                delete token
                delete user
                delete pass
                delete newPass
                delete totp
              }
            }
          '';
          extraConfig = ''
            tls ${certificate} ${certificate} {
              protocols tls1.3
              curves x25519mlkem768
            }

            header {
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

            @technitium host technitium.${domain}
            handle @technitium {
              reverse_proxy https://${technitium}:53443 {
                # Its dashboard only has a self-signed certificate.
                transport http {
                  tls_insecure_skip_verify
                  tls_curves x25519mlkem768
                }
              }
            }

            handle {
              abort
            }
          '';
        };
      };

      # Caddy keeps its state in its home, as with the module's own user.
      users.users.proxy.home = "/var/lib/caddy";

      # Starts once the host has handed the certificate over, and restarts for each new one. The
      # directory is watched, as a file that doesn't exist yet isn't.
      systemd.services.caddy.unitConfig.ConditionPathExists = certificate;
      systemd.services.caddy.serviceConfig = {
        # Only binding to 80 and 443. The package's unit also grants CAP_NET_ADMIN, for HTTP/3.
        AmbientCapabilities = [
          ""
          "CAP_NET_BIND_SERVICE"
        ];
        CapabilityBoundingSet = "CAP_NET_BIND_SERVICE";
        # Nothing runs from a writable directory.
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
