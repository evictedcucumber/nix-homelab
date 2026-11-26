# The wildcard certificate for the host's domain, which the containers serve TLS with. Issued
# here through Cloudflare's DNS, so only its _acme-challenge TXT record is ever public, and
# handed to each container by its certificate.nix.
{ config, lib, ... }:
let
  domain = config.networking.domain;
  token = "cloudflare-dns-api-token";
  # A number, because the build checks the rules where the user doesn't exist. The module
  # doesn't give the acme user an id of its own, and 399 is the last one NixOS leaves static.
  acmeUid = 399;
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
    };
  };

  # Only the issuing, to Cloudflare's API and Let's Encrypt, which are public addresses.
  hostFirewall.extraOutputRules = ''
    meta skuid ${toString acmeUid} ip daddr != { ${lib.concatStringsSep ", " (import ./non-public.nix)} } tcp dport 443 accept
  '';
}
