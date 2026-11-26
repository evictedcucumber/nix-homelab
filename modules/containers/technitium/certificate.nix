# The wildcard certificate for the host's domain, which Technitium serves DNS over TLS and
# HTTPS with. Issued here through Cloudflare's DNS, so only its _acme-challenge TXT record is
# ever public, and handed to the container as a PKCS #12 file.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  domain = config.networking.domain;
  certDir = config.security.acme.certs.${domain}.directory;
  token = "cloudflare-dns-api-token";
  # A number, because the build checks the rules where the user doesn't exist. The module
  # doesn't give the acme user an id of its own, and 399 is the last one NixOS leaves static.
  acmeUid = 399;
  technitiumDir = import ../framework/host-dir.nix "technitium";
  pfx = "${technitiumDir}/dns-tls.pfx";

  writePfx = pkgs.writeShellApplication {
    name = "technitium-dns-certificate";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.openssl
    ];
    text = ''
      # Until then the module only has a self-signed certificate.
      if [ ! -e ${certDir}/acme-success ]; then
        echo "No issued certificate yet."
        exit 0
      fi

      # In the same directory, so the rename is atomic and Technitium never reads half a file.
      tmp=$(mktemp ${technitiumDir}/.dns-tls.XXXXXX)
      trap 'rm -f -- "$tmp"' EXIT
      openssl pkcs12 -export -inkey ${certDir}/key.pem -in ${certDir}/fullchain.pem -passout pass: -out "$tmp"
      mv -- "$tmp" ${pfx}
      echo "Wrote ${pfx}."
    '';
  };
in
{
  sops.secrets.${token} = { };

  users.users.acme.uid = acmeUid;

  security.acme = {
    acceptTerms = true;
    certs.${domain} = {
      domain = "*.${domain}";
      dnsProvider = "cloudflare";
      credentialFiles.CF_DNS_API_TOKEN_FILE = config.sops.secrets.${token}.path;
      # The host can't reach Cloudflare's nameservers on port 53, so lego waits for the record
      # to show up in the host's own resolver, which dnsdist answers from Cloudflare's.
      dnsAuthoritativePropagationCheck = false;
      dnsRecursivePropagationCheck = true;
      dnsResolver = "127.0.0.1:5300";
      # A restart, not a reload, so a unit that failed earlier runs again too.
      postRun = "systemctl --no-block restart technitium-dns-certificate.service";
    };
  };

  # Only the issuing, to Cloudflare's API and Let's Encrypt, which are public addresses.
  hostFirewall.extraOutputRules = ''
    meta skuid ${toString acmeUid} ip daddr != { ${lib.concatStringsSep ", " (import ./non-public.nix)} } tcp dport 443 accept
  '';

  systemd.services.technitium-dns-certificate = {
    description = "Give Technitium the DNS certificate";
    wantedBy = [ "multi-user.target" ];
    # The container's start creates the directory.
    after = [ "container@technitium.service" ];
    unitConfig.RequiresMountsFor = technitiumDir;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = lib.getExe writePfx;
      # The container's own user on the host, which owns the file. The acme group can read
      # the key.
      User = "technitium";
      Group = "technitium";
      SupplementaryGroups = "acme";
      UMask = "0077";
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ReadWritePaths = technitiumDir;
      ProtectHome = true;
      PrivateTmp = true;
      PrivateDevices = true;
      PrivateNetwork = true;
      RestrictAddressFamilies = "AF_UNIX";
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
