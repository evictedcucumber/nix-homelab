# Reaching a container from the host's network, on an address of its own that the host
# forwards to the container. A host's lan.prefix and the container's hostNumber give the address,
# and the host puts it on its interface.
{ config, lib, ... }:
let
  host = config;
  withNumber = lib.filterAttrs (_: c: c.lan.hostNumber != null) config.containers;
  numbers = lib.mapAttrsToList (_: c: c.lan.hostNumber) withNumber;
  duplicates = xs: lib.unique (lib.filter (x: lib.count (y: y == x) xs > 1) xs);

  addresses = lib.filter (a: a != null) (lib.mapAttrsToList (_: c: c.lan.address) config.containers);

  ports = lib.concatMap (c: c.lan.ports) (lib.attrValues config.containers);

  sources = "{ ${lib.concatStringsSep ", " (import ../../nixos/lan-sources.nix)} }";

  exposed = lib.filterAttrs (_: c: c.lan.address != null && c.localAddress != null) config.containers;

  match =
    p:
    if lib.length p.protocols == 1 then
      "${lib.head p.protocols} dport ${toString p.port}"
    else
      "meta l4proto { ${lib.concatStringsSep ", " p.protocols} } th dport ${toString p.port}";

  dnat = c: p: "${match p} dnat to ${c.localAddress}";

  # The second rule lets a container reach another's LAN address, which a name in the zone
  # points to, at the container's own address. The forward chain still passes it only where
  # that container's allowFrom permits the source.
  prerouting =
    c:
    lib.concatMapStringsSep "\n" (p: ''
      iifname != "lo" iifname != "ve-*" ip daddr ${c.lan.address} ip saddr ${sources} ${dnat c p}
      iifname "ve-*" ip daddr ${c.lan.address} ${dnat c p}'') c.lan.ports;

  # The drop keeps the host's own services, such as SSH, off this address.
  table = c: {
    family = "ip";
    content = ''
      chain prerouting {
        type nat hook prerouting priority dstnat; policy accept;

        ${prerouting c}
      }

      chain input {
        type filter hook input priority filter - 1; policy accept;

        iifname != "lo" ip daddr ${c.lan.address} drop
      }
    '';
  };
in
{
  imports = [ ../../nixos/lan.nix ];

  options.containers = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule (
        { config, ... }:
        {
          options.lan = {
            hostNumber = lib.mkOption {
              type = lib.types.nullOr (lib.types.ints.between 1 254);
              default = null;
              example = 3;
              description = "Last octet of the address on the host's lan.prefix.";
            };

            address = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default =
                if host.lan.prefix != null && config.lan.hostNumber != null then
                  "${host.lan.prefix}.${toString config.lan.hostNumber}"
                else
                  null;
              defaultText = lib.literalExpression ''"''${config.lan.prefix}.''${hostNumber}" when both are set, else null'';
              example = "172.16.0.3";
              description = "Address on the host's network to reach the container on. Null leaves it unreachable from outside.";
            };

            ports = lib.mkOption {
              type = lib.types.listOf (
                lib.types.submodule {
                  options = {
                    port = lib.mkOption {
                      type = lib.types.port;
                      description = "Port on the address.";
                    };
                    protocols = lib.mkOption {
                      type = lib.types.listOf (
                        lib.types.enum [
                          "tcp"
                          "udp"
                        ]
                      );
                      default = [ "tcp" ];
                      description = "Protocols to forward.";
                    };
                  };
                }
              );
              default = [ ];
              description = "What the address forwards to the container, and only to clients on the networks in modules/nixos/lan-sources.nix.";
            };
          };
        }
      )
    );
  };

  config = lib.mkMerge [
    (lib.mkIf (config.lan.prefix != null) {
      networking.interfaces.${config.lan.interface}.ipv4.addresses = map (n: {
        address = "${config.lan.prefix}.${toString n}";
        prefixLength = 24;
      }) (lib.sort lib.lessThan numbers);

      assertions = [
        {
          assertion = !lib.any (n: n == config.lan.hostNumber || n == config.lan.gateway) numbers;
          message = "A container's lan.hostNumber is the host's own or the gateway's last octet (${toString config.lan.hostNumber}, ${toString config.lan.gateway}).";
        }
      ];
    })
    {
      assertions = [
        {
          assertion = duplicates numbers == [ ];
          message = "Containers share lan.hostNumber ${
            lib.concatMapStringsSep ", " toString (duplicates numbers)
          }.";
        }
        {
          assertion = duplicates addresses == [ ];
          message = "Containers share lan.address ${lib.concatStringsSep ", " (duplicates addresses)}.";
        }
        {
          assertion = lib.all (p: p.protocols != [ ] && lib.allUnique p.protocols) ports;
          message = "Each containers.<name>.lan.ports entry needs at least one protocol, with none repeated.";
        }
      ]
      ++ lib.mapAttrsToList (name: c: {
        assertion = lib.any (interface: lib.any (a: a.address == c.lan.address) interface.ipv4.addresses) (
          lib.attrValues config.networking.interfaces
        );
        message = "containers.${name}.lan.address ${c.lan.address} must also be set on one of the host's interfaces.";
      }) exposed;

      networking.nftables.tables = lib.mapAttrs' (
        name: c: lib.nameValuePair "${name}-dnat" (table c)
      ) exposed;
    }
  ];
}
