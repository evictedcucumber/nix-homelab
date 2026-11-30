# Gives Caddy the wildcard certificate as one PEM file with the key and the chain, `tls/certificate.pem`,
# because the container can't reach Let's Encrypt itself.
{
  config,
  lib,
  pkgs,
  ...
}:
import ../certificate-handoff.nix { inherit config lib pkgs; } {
  container = "proxy";
  certificate = config.networking.domain;
  description = "Give Caddy the certificate";
  runtimeInputs = [ ];
  text =
    { certDir, hostDir }:
    ''
      # The container creates the directory too. One file, so Caddy never sees a key that doesn't
      # match the certificate.
      install -d -o proxy -g proxy -m 0700 -- ${hostDir}/tls
      place ${certDir}/full.pem ${hostDir}/tls/certificate.pem
      echo "Wrote ${hostDir}/tls/certificate.pem."
    '';
}
