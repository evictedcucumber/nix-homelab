# Gives Technitium the certificate as a PKCS #12 file with no password, which it needs for
# DNS over TLS and HTTPS.
{
  config,
  lib,
  pkgs,
  ...
}:
import ../certificate-handoff.nix { inherit config lib pkgs; } {
  container = "technitium";
  description = "Give Technitium the DNS certificate";
  runtimeInputs = [
    pkgs.coreutils
    pkgs.openssl
  ];
  text =
    { certDir, hostDir }:
    ''
      # In the same directory, so the rename is atomic and Technitium never reads half a file.
      tmp=$(mktemp ${hostDir}/.dns-tls.XXXXXX)
      trap 'rm -f -- "$tmp"' EXIT
      openssl pkcs12 -export -inkey ${certDir}/key.pem -in ${certDir}/fullchain.pem -passout pass: -out "$tmp"
      mv -- "$tmp" ${hostDir}/dns-tls.pfx
      echo "Wrote ${hostDir}/dns-tls.pfx."
    '';
}
