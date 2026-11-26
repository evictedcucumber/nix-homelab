# Gives Technitium the dns.<domain> certificate as a PKCS #12 file with no password, which it
# needs for DNS over TLS and HTTPS.
{
  config,
  lib,
  pkgs,
  ...
}:
import ../certificate-handoff.nix { inherit config lib pkgs; } {
  container = "technitium";
  certificate = "dns.${config.networking.domain}";
  description = "Give Technitium the DNS certificate";
  runtimeInputs = [ pkgs.openssl ];
  text =
    { certDir, hostDir }:
    ''
      # In the unit's private /tmp.
      pfx=$(mktemp)
      openssl pkcs12 -export -inkey ${certDir}/key.pem -in ${certDir}/fullchain.pem -passout pass: -out "$pfx"
      place "$pfx" ${hostDir}/dns-tls.pfx
      rm -- "$pfx"
      echo "Wrote ${hostDir}/dns-tls.pfx."
    '';
}
