# Defaults for `containers.<name>`, which each need a `localAddress`, a `uid` and a `config`. Name a
# container after its service, which is also its hostname. A veth per container, not a bridge,
# so traffic between containers crosses the host's default-deny forward chain.
{ config, lib, ... }:
let
  host = config;
  prefix = "10.233.0";
  subnet = "${prefix}.0/24";
  hostAddress = "${prefix}.1";

  nspawnFlags = import ./nspawn-flags.nix;

  containers = lib.attrValues config.containers;
  addresses = map (c: c.localAddress) containers;

  # Only a bare address: a CIDR one would give the container's interface a wider route.
  validAddress =
    a:
    let
      match =
        if a == null then null else builtins.match "${lib.escapeRegex prefix}\\.([1-9][0-9]{0,2})" a;
      octet = lib.toInt (lib.head match);
    in
    match != null && octet >= 2 && octet <= 254;

  # The flags the framework itself adds: ownership, the data bind (users.nix), credentials.
  # Anything else, including an entry with several flags in it, breaks the isolation.
  frameworkFlags =
    name: c:
    [ nspawnFlags.ownership ]
    ++ lib.optional (c.dataDir != null) (nspawnFlags.bind name c.dataDir)
    ++ map (id: nspawnFlags.credential id host.sops.secrets.${id}.path) c.credentials;

  # Each option a container could use to regain host privileges, with whether it is left alone.
  containerAssertions =
    name: c:
    lib.mapAttrsToList
      (option: ok: {
        assertion = ok;
        message = "containers.${name}.${option} would give the container host privileges.";
      })
      {
        inherit (c) privateNetwork;
        privateUsers = c.privateUsers == "pick";
        hostBridge = c.hostBridge == null;
        interfaces = c.interfaces == [ ];
        macvlans = c.macvlans == [ ];
        extraVeths = c.extraVeths == { };
        additionalCapabilities = c.additionalCapabilities == [ ];
        enableTun = !c.enableTun;
        allowedDevices = c.allowedDevices == [ ];
        bindMounts = c.bindMounts == { };
        forwardPorts = c.forwardPorts == [ ];
        # The flags are word-split, so whitespace in a dataDir or credential name would add flags.
        extraFlags =
          lib.sort lib.lessThan c.extraFlags == lib.sort lib.lessThan (frameworkFlags name c)
          && lib.all (f: builtins.match "[^[:space:]]*" f != null) c.extraFlags;
      };

  # nspawn gets the dataDir in a flag.
  validDataDir =
    d:
    builtins.match "(/[A-Za-z0-9_.-]+)+" d != null
    && !lib.any (s: s == "." || s == "..") (lib.splitString "/" d);

  # The name becomes a host user, group and directory. NixOS limits its length itself.
  # Group members or another uid would merge into the container's own host user and group.
  validationAssertions =
    name: c:
    let
      group = host.users.groups.${name};
    in
    [
      {
        assertion = builtins.match "[a-z][a-z0-9-]*" name != null;
        message = "containers.${name}: the name must match [a-z][a-z0-9-]*.";
      }
      {
        assertion = c.dataDir == null || validDataDir c.dataDir;
        message = "containers.${name}.dataDir must be a normalised absolute path of letters, digits, `_`, `.`, `-` and `/`, with no `..` or trailing slash.";
      }
      {
        assertion = group.members == [ ] && group.gid == c.uid;
        message = "containers.${name}: the host already has a user or group called ${name}, which would merge with the container's. Rename the container.";
      }
    ];

  dns = config.containerDns;
  dnsAddress = config.containers.${dns}.localAddress;
  dnsRule = ''iifname "ve-*" oifname "ve-${dns}" ip daddr ${dnsAddress} tcp dport 853 accept'';
  # Per container, so one can't flood the server the LAN also uses. Far above normal lookups.
  dnsLimitRule = ''iifname "ve-*" oifname "ve-${dns}" ct state new add @dns-rate { ip saddr limit rate over 50/second burst 100 packets } drop'';
  # Answers, and only the ICMP errors DNS and TCP need, not redirects.
  dnsReplyRules = ''
    iifname "ve-${dns}" oifname "ve-*" ct state established accept
    iifname "ve-${dns}" oifname "ve-*" ct state related icmp type { destination-unreachable, time-exceeded } accept
  '';

  # Each container's allowFrom as the connections it permits, with the container's address.
  allowed = lib.concatLists (
    lib.mapAttrsToList (
      dst: c:
      lib.concatLists (
        lib.mapAttrsToList (
          src: ports:
          map (port: {
            inherit src dst port;
            address = c.localAddress;
          }) ports
        ) c.config.containerFirewall.allowFrom
      )
    ) config.containers
  );
  allowRule =
    a:
    ''iifname "ve-${a.src}" oifname "ve-${a.dst}" ip daddr ${a.address} tcp dport ${toString a.port} accept'';
  replyRule =
    a: ''iifname "ve-${a.dst}" oifname "ve-${a.src}" ct state { established, related } accept'';

  # Each container's hostPorts, for the host's input chain and firewall.
  hostPortContainers = lib.filterAttrs (_: ports: ports != [ ]) (
    lib.mapAttrs (_: c: c.config.containerFirewall.hostPorts) config.containers
  );
  hostPortRule =
    name: ports:
    ''iifname "ve-${name}" ip daddr ${hostAddress} tcp dport { ${
      lib.concatMapStringsSep ", " toString ports
    } } accept'';
in
{
  options.containerDns = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    example = "technitium";
    description = "Container the others resolve names through, over strict DNS over TLS to dns.<domain> at its address.";
  };

  options.containers = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule (
        { name, ... }:
        let
          # The DNS container resolves through its own server, in plain DNS.
          overTls = dns != null && name != dns;
        in
        {
          # Not mkDefault except autoStart, so a container can't override them: the firewalls and
          # guard below rely on them to contain it.
          config = {
            privateNetwork = true;
            privateUsers = "pick";
            extraFlags = [ nspawnFlags.ownership ];
            autoStart = lib.mkDefault true;
            inherit hostAddress;

            config = {
              imports = [ ../guest/base.nix ];

              containerFirewall.hostAddress = hostAddress;

              networking = {
                # With the hostName NixOS sets from the attribute name, this makes <service>.<domain>.
                inherit (host.networking) domain;
                enableIPv6 = false;
                nameservers = lib.optional (dns != null) dnsAddress;
                # The host's resolv.conf points at its own loopback.
                useHostResolvConf = false;
              };

              services.resolved = lib.mkIf overTls {
                enable = true;
                settings.Resolve = {
                  DNS = [ "${dnsAddress}#dns.${host.networking.domain}" ];
                  DNSOverTLS = "yes";
                  Domains = [ "~." ];
                  FallbackDNS = [ ];
                };
              };

              system.stateVersion = lib.mkDefault host.system.stateVersion;
            };
          };
        }
      )
    );
  };

  config = lib.mkIf (config.containers != { }) {
    assertions = [
      {
        assertion = lib.allUnique addresses && lib.all validAddress addresses;
        message = "Give each container in `containers` a unique localAddress in ${subnet}, other than ${hostAddress}.";
      }
      {
        assertion = config.networking.nftables.enable && config.networking.firewall.filterForward;
        message = "Containers need networking.nftables.enable and networking.firewall.filterForward, or the host forwards their traffic unfiltered.";
      }
      {
        assertion = lib.all (a: config.containers ? ${a.src}) allowed;
        message = "containerFirewall.allowFrom names a container that isn't in `containers`.";
      }
      {
        assertion = dns == null || config.containers ? ${dns};
        message = "containerDns names a container that isn't in `containers`.";
      }
    ]
    ++ lib.concatLists (lib.mapAttrsToList containerAssertions config.containers)
    ++ lib.concatLists (lib.mapAttrsToList validationAssertions config.containers);

    # The guard only lets these through: the firewall below still has to accept them.
    networking.firewall.interfaces = lib.mapAttrs' (
      name: ports: lib.nameValuePair "ve-${name}" { allowedTCPPorts = ports; }
    ) hostPortContainers;

    boot.kernel.sysctl."net.ipv4.conf.all.forwarding" = 1;

    # Container files keep their in-container UIDs on disk, which can match host users.
    systemd.tmpfiles.rules = [ "d /var/lib/nixos-containers 0700 root root -" ];

    networking.firewall.extraForwardRules = lib.concatStringsSep "\n" (
      map allowRule allowed ++ lib.optional (dns != null) dnsRule
    );

    networking.nftables.tables.container-guard = {
      family = "inet";
      content = ''
        set dns-rate {
          type ipv4_addr
          flags dynamic
          timeout 1m
        }

        chain prerouting {
          type filter hook prerouting priority mangle; policy accept;

          # The firewall's reverse path check is loose, which lets a container forge sources.
          iifname "ve-*" fib saddr . iif oif missing drop
          # Nor can the LAN, whose replies, once DNATed to a container, would pass the forward chain.
          iifname != "lo" iifname != "ve-*" ip saddr ${subnet} drop
        }

        chain input {
          type filter hook input priority filter - 1; policy accept;

          # Runs before the firewall, which accepts SSH on every interface.
          iifname "ve-*" meta nfproto ipv6 drop
          ${lib.concatStringsSep "\n" (lib.mapAttrsToList hostPortRule hostPortContainers)}
          iifname "ve-*" ct state != { established, related } drop
        }

        chain forward {
          type filter hook forward priority filter - 1; policy accept;

          # Runs before the firewall, which accepts anything DNATed by another container's forwardPorts.
          iifname "ve-*" meta nfproto ipv6 drop
          ${lib.concatMapStringsSep "\n" (a: "${allowRule a}\n${replyRule a}") allowed}
          ${lib.optionalString (dns != null) "${dnsLimitRule}\n${dnsRule}\n${dnsReplyRules}"}
          iifname "ve-*" oifname "ve-*" drop
        }
      '';
    };

    # Not networking.nat, which also accepts all forwarded traffic from these containers.
    networking.nftables.tables.container-nat = {
      family = "ip";
      content = ''
        chain postrouting {
          type nat hook postrouting priority srcnat; policy accept;

          ip saddr ${subnet} oifname != "ve-*" masquerade
        }
      '';
    };
  };
}
