# Gives Nginx Proxy Manager the certificate as PEM files in `tls`, which it uploads as a custom
# certificate, because the container can't reach Let's Encrypt itself.
{
  config,
  lib,
  pkgs,
  ...
}:
import ../certificate-handoff.nix { inherit config lib pkgs; } {
  container = "proxy";
  description = "Give Nginx Proxy Manager the certificate";
  runtimeInputs = [ pkgs.coreutils ];
  text =
    { certDir, hostDir }:
    ''
      # Staged beside the target, so each rename is atomic. The certificate goes last, because
      # the container watches it and reads the key when it changes.
      mkdir -p -- ${hostDir}/tls
      tmp=$(mktemp -d ${hostDir}/tls/.XXXXXX)
      trap 'rm -rf -- "$tmp"' EXIT
      cp -- ${certDir}/key.pem "$tmp/privkey.pem"
      cp -- ${certDir}/fullchain.pem "$tmp/fullchain.pem"
      mv -- "$tmp/privkey.pem" ${hostDir}/tls/privkey.pem
      mv -- "$tmp/fullchain.pem" ${hostDir}/tls/fullchain.pem
      echo "Wrote ${hostDir}/tls."
    '';
}
