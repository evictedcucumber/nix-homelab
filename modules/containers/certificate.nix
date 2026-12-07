# The certificates the containers serve TLS with: a wildcard for the host's domain, and one for
# dns.<domain> alone, so the DNS server never holds the key to the other names. Issued here
# through Cloudflare's DNS, so only their _acme-challenge TXT records are ever public, and
# handed to each container by its certificate.nix.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  domain = config.networking.domain;
  token = "cloudflare-dns-api-token";
  # A number, because the build checks the rules where the user doesn't exist. The module
  # doesn't give the acme user an id of its own, and 399 is the last one NixOS leaves static.
  acmeUid = 399;
  inherit (config.certificate) staging;
  orders = map (cert: "acme-order-renew-${cert}.service") (lib.attrNames config.security.acme.certs);
in
{
  options.certificate.staging = lib.mkEnableOption "Let's Encrypt's staging service, for a host that is reinstalled often. Its limits are far higher, but only this host's containers trust its certificates";

  # The containers check the certificate in DNS over TLS.
  options.containers = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule {
        config.config.security.pki.certificateFiles = lib.optionals staging (
          import ../letsencrypt-staging-roots
        );
      }
    );
  };

  config = {
    sops.secrets.${token}.restartUnits = orders;

    # The token is missing on a fresh install until `just secrets-push` and the next deploy, and
    # sops-nix restarts nothing for that first decryption. Until then the orders skip their start
    # instead of failing, and they run once it shows up. The skip leaves the ACME module's account
    # target active, so it no longer has the first order create the shared account before the
    # others run. They wait for it here instead.
    systemd.services = lib.genAttrs (map (lib.removeSuffix ".service") orders) (name: {
      unitConfig.ConditionPathExists = config.sops.secrets.${token}.path;
      after = lib.remove "${name}.service" (lib.take 1 orders);
      # lego saves an account's key before it first reaches the server. If that fails, every later
      # run only looks the account up, which the server doesn't have, and never registers it.
      # Removing the unregistered account lets the next run register a new one.
      preStart = ''
        for account in accounts/*/*/account.json; do
          [ -e "$account" ] || continue
          if ! ${lib.getExe pkgs.jq} -e '.registration.status // "" | length > 0' "$account" > /dev/null; then
            echo "removing the unregistered ACME account in $(dirname "$account")" >&2
            rm -f -- "$(dirname "$account")"/*
          fi
        done
      '';
    });
    systemd.paths.cloudflare-token = {
      wantedBy = [ "paths.target" ];
      pathConfig = {
        PathExists = config.sops.secrets.${token}.path;
        Unit = "cloudflare-token.target";
      };
    };
    systemd.targets.cloudflare-token.wants = orders;

    users.users.acme.uid = acmeUid;

    security.acme = {
      acceptTerms = true;
      defaults = {
        # The strongest key Let's Encrypt signs; it has no post-quantum one yet.
        keyType = "ec384";
        dnsProvider = "cloudflare";
        credentialFiles.CF_DNS_API_TOKEN_FILE = config.sops.secrets.${token}.path;
        # The host can't reach Cloudflare's nameservers on port 53, so lego waits for the record
        # to show up in the host's own resolver, which dnsdist answers from Cloudflare's.
        dnsAuthoritativePropagationCheck = false;
        dnsRecursivePropagationCheck = true;
        dnsResolver = "127.0.0.1:5300";
        server = lib.mkIf staging "https://acme-staging-v02.api.letsencrypt.org/directory";
      };
      certs = {
        ${domain}.domain = "*.${domain}";
        "dns.${domain}" = { };
      };
    };

    # Only the issuing, to Cloudflare's API and Let's Encrypt, which are public addresses.
    hostFirewall.extraOutputRules = ''
      meta skuid ${toString acmeUid} ip daddr != { ${lib.concatStringsSep ", " (import ./non-public.nix)} } tcp dport 443 accept
    '';
  };
}
