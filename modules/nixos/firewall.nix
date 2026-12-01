# Default deny in, out and forward. Only inbound SSH, which the openssh module opens, and
# outbound NTP, NTS key exchange and DNS over TLS are allowed. Deploys are pushed from the
# control node over SSH. The host can also connect to its containers, whose own firewalls
# decide. A module adds more with hostFirewall.extraOutputRules.
{ config, lib, ... }:
let
  # A number, because the build checks the rules where the user doesn't exist.
  chrony = toString config.ids.uids.chrony;
  dnsServers = map (u: u.address) (import ./dns-upstreams.nix);
in
{
  options.hostFirewall.extraOutputRules = lib.mkOption {
    type = lib.types.lines;
    default = "";
    example = "meta skuid 1000 tcp dport 443 accept";
    description = "nftables rules for the host's own outbound connections. Match users by number.";
  };

  config.networking = {
    # The firewall always accepts ICMPv6 and DHCPv6, and IPv6 can't work without outbound NDP.
    enableIPv6 = false;

    nftables = {
      enable = true;
      tables.egress = {
        family = "inet";
        content = ''
          chain output {
            type filter hook output priority filter; policy drop;

            oifname { "lo", "ve-*" } accept
            ct state { established, related } accept
            # Only chrony, so nothing else can leave through the time ports.
            meta skuid ${chrony} udp dport 123 accept
            meta skuid ${chrony} tcp dport 4460 accept
            ip daddr { ${lib.concatStringsSep ", " dnsServers} } tcp dport 853 accept
            ${config.hostFirewall.extraOutputRules}
          }
        '';
      };
      # Limits new SSH connections per address. Runs before the firewall, because
      # extraInputRules comes after its SSH accept.
      tables.ssh-limit = {
        family = "inet";
        content = ''
          # Capped, so spoofed sources can't grow it without limit. Once full, new sources
          # aren't limited until entries time out; sshd's PerSourcePenalties still apply.
          set new_connections {
            type ipv4_addr
            size 65536
            flags dynamic, timeout
            timeout 5m
          }

          chain input {
            type filter hook input priority filter - 1; policy accept;

            tcp dport { ${
              lib.concatMapStringsSep ", " toString config.services.openssh.ports
            } } ct state new add @new_connections { ip saddr limit rate over 30/minute } drop
          }
        '';
      };
    };

    firewall = {
      allowPing = false;
      filterForward = true;
    };
  };
}
