# Technitium DNS Server in a container, with DNS, DNS over TLS and DNS over HTTPS on an address
# of its own on the host's network. Its web interface is only reachable through the proxy. It
# forwards to its upstreams directly over TLS, not through the host, and downloads its
# blocklists over HTTPS from public addresses only.
{ config, lib, ... }:
let
  dataDir = "/var/lib/technitium-dns-server";
  upstreams = import ../../nixos/dns-upstreams.nix;
  nonPublic = lib.concatStringsSep ", " (import ../non-public.nix);
  addresses =
    lib.mapAttrs (_: name: config.containers.${name}.lan.address) {
      dns = "technitium";
      proxy = "proxy";
      technitium = "proxy";
    }
    // {
      ${config.networking.hostName} =
        if config.lan.prefix == null then
          null
        else
          "${config.lan.prefix}.${toString config.lan.hostNumber}";
    };
  # The LAN, and the containers, which use this server for DNS from their own addresses.
  recursionSources =
    import ../../nixos/lan-sources.nix
    ++ lib.mapAttrsToList (_: c: "${c.localAddress}/32") config.containers;
  # Without a LAN address a name has nothing to point to.
  records = lib.filterAttrs (_: address: address != null) addresses;
in
{
  imports = [
    ../framework
    ./certificate.nix
  ];

  containerDns = "technitium";

  containers.technitium = {
    localAddress = "10.233.0.2";
    uid = 3000;
    inherit dataDir;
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
      { port = 853; }
      { port = 443; }
    ];

    specialArgs = {
      inherit
        upstreams
        nonPublic
        recursionSources
        records
        dataDir
        ;
    };

    config = {
      imports = [ ./dns-server.nix ];

      # Only the proxy, which forwards technitium.<domain> to the web interface.
      containerFirewall.allowFrom.proxy = [ 53443 ];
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
