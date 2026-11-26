# Gives Nginx Proxy Manager the wildcard certificate as PEM files in `tls`, which it uploads as
# a custom certificate, because the container can't reach Let's Encrypt itself.
{
  config,
  lib,
  pkgs,
  ...
}:
import ../certificate-handoff.nix { inherit config lib pkgs; } {
  container = "proxy";
  certificate = config.networking.domain;
  description = "Give Nginx Proxy Manager the certificate";
  runtimeInputs = [ ];
  text =
    { certDir, hostDir }:
    ''
      # The container creates the directory too. The certificate goes last, as a key that
      # doesn't match it yet only fails the upload, which the container retries.
      install -d -o proxy -g proxy -m 0700 -- ${hostDir}/tls
      place ${certDir}/key.pem ${hostDir}/tls/privkey.pem
      place ${certDir}/fullchain.pem ${hostDir}/tls/fullchain.pem
      echo "Wrote ${hostDir}/tls."
    '';
}
