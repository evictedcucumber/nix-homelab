# Technitium DNS Server in a container, with DNS and its web interface on an address of its own
# on the host's network. It forwards to Cloudflare directly over TLS, not through the host, and
# downloads its blocklists over HTTPS from public addresses only.
{ config, lib, ... }:
let
  # Cloudflare's, without the host's Quad9 fallback.
  upstreams = lib.filter (u: u.name == "one.one.one.one") (import ../../nixos/dns-upstreams.nix);
  # Never reachable for the blocklist downloads, so HTTPS can't reach the LAN or the host.
  nonPublic = lib.concatStringsSep ", " [
    "0.0.0.0/8"
    "10.0.0.0/8"
    "100.64.0.0/10"
    "127.0.0.0/8"
    "169.254.0.0/16"
    "172.16.0.0/12"
    "192.168.0.0/16"
    "224.0.0.0/3"
  ];
  addresses =
    lib.mapAttrs (_: name: config.containers.${name}.lan.address) {
      dns = "technitium";
      proxy = "proxy";
      technitium = "proxy";
      nginx = "proxy";
    }
    // {
      ${config.networking.hostName} =
        if config.lan.prefix == null then
          null
        else
          "${config.lan.prefix}.${toString config.lan.hostNumber}";
    };
  # Without a LAN address a name has nothing to point to.
  records = lib.filterAttrs (_: address: address != null) addresses;
in
{
  imports = [ ../framework ];

  containerDns = "technitium";

  containers.technitium = {
    localAddress = "10.233.0.2";
    uid = 3000;
    dataDir = "/var/lib/technitium-dns-server";
    credentials = [ "technitium-admin-password" ];
    lan.hostNumber = 100;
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

    specialArgs = { inherit upstreams nonPublic records; };

    config = {
      imports = [ ./dns-server.nix ];

      # Only the proxy, which forwards technitium.<domain> to the web interface.
      containerFirewall.allowFrom.proxy = [ 443 ];
    };
  };

  # Only these, which the container's own firewall also opens.
  networking.firewall.extraForwardRules = ''
    iifname "ve-technitium" ip daddr { ${
      lib.concatMapStringsSep ", " (u: u.address) upstreams
    } } tcp dport 853 accept
    iifname "ve-technitium" ip daddr != { ${nonPublic} } tcp dport 443 accept
  '';
}
