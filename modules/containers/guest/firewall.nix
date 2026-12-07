# A container's own default-deny firewall, in and out, separate from the host's. Traffic
# has to pass both, so what the host allows stays blocked until the container allows it too.
{ config, lib, ... }:
let
  cfg = config.containerFirewall;
  # A container with resolved uses DNS over TLS, set by the framework. One without it is the DNS server.
  dnsPorts =
    if config.services.resolved.enable then
      "tcp dport 853"
    else
      "meta l4proto { tcp, udp } th dport 53";
in
{
  options.containerFirewall = {
    allowFrom = lib.mkOption {
      type = lib.types.attrsOf (lib.types.listOf lib.types.port);
      default = { };
      example = {
        web = [ 8080 ];
      };
      description = "TCP ports other containers, by name, can connect to. Opens them here, and the host forwards only these, from only those containers.";
    };

    extraOutputRules = lib.mkOption {
      type = lib.types.lines;
      default = "";
      example = "tcp dport 443 accept";
      description = "nftables rules for outbound connections, which the host must also forward.";
    };
  };

  config.networking = {
    firewall = {
      enable = true;
      allowPing = false;
      filterForward = true;
      allowedTCPPorts = lib.concatLists (lib.attrValues cfg.allowFrom);
    };

    nftables = {
      enable = true;
      tables.egress = {
        family = "inet";
        content = ''
          chain output {
            type filter hook output priority filter; policy drop;

            oifname "lo" accept
            ct state { established, related } accept
            ${lib.optionalString (config.networking.nameservers != [ ]) ''
              ip daddr { ${lib.concatStringsSep ", " config.networking.nameservers} } ${dnsPorts} accept
            ''}
            ${cfg.extraOutputRules}
          }
        '';
      };
    };
  };
}
