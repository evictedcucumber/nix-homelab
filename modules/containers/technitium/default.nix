# Technitium DNS Server in a container, with DNS and its web interface on an address of its own
# on the host's network. It forwards to Cloudflare directly over TLS, not through the host.
{ config, lib, ... }:
let
  # Cloudflare's, without the host's Quad9 fallback.
  upstreams = lib.filter (u: u.name == "one.one.one.one") (import ../../nixos/dns-upstreams.nix);
in
{
  imports = [ ../framework ];

  containers.technitium = {
    localAddress = "10.233.0.2";
    uid = 3000;
    dataDir = "/var/lib/${config.containers.technitium.config.systemd.services.technitium-dns-server.serviceConfig.StateDirectory}";
    credentials = [ "technitium-admin-password" ];
    lan.hostNumber = 3;
    lan.ports = [
      {
        port = 53;
        protocols = [
          "tcp"
          "udp"
        ];
      }
      { port = 80; }
      { port = 443; }
    ];

    specialArgs = { inherit upstreams; };

    config.imports = [
      ./dns-server.nix
    ];
  };

  # Only these, which the container's own firewall also opens.
  networking.firewall.extraForwardRules = ''
    iifname "ve-technitium" ip daddr { ${
      lib.concatMapStringsSep ", " (u: u.address) upstreams
    } } tcp dport 853 accept
  '';
}
