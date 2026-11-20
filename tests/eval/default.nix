# Evaluates the hosts with one thing broken at a time and checks which assertion fails.
# Only `config.assertions` is forced, never the system build.
{
  lib,
  pkgs,
  hosts,
}:
let
  failed =
    host: modules:
    let
      cfg = if modules == [ ] then host else host.extendModules { inherit modules; };
    in
    map (a: a.message) (lib.filter (a: !a.assertion) cfg.config.assertions);

  container = address: uid: {
    localAddress = address;
    inherit uid;
    config = { };
  };

  # Passes when exactly one assertion fails and it contains `expect`, or, if `expect` is null, none does.
  mkCase =
    name: host: modules: expect:
    let
      msgs = failed host modules;
      hit = lib.any (m: lib.hasInfix expect m) msgs;
    in
    {
      inherit name;
      ok = if expect == null then msgs == [ ] else hit && lib.length msgs == 1;
      detail = builtins.toJSON msgs;
    };

  d = hosts.dcyclops;

  # A key sops leaves in the clear, with its value encrypted.
  encrypted = file: key: lib.hasInfix "\n${key}: ENC[" ("\n" + builtins.readFile file);
  secretsCase =
    name: host:
    let
      missing = lib.filter (s: !encrypted s.sopsFile s.key) (lib.attrValues host.config.sops.secrets);
    in
    {
      name = "${name}'s secrets file is encrypted and holds every secret";
      ok = missing == [ ];
      detail = "missing or unencrypted: ${toString (map (s: s.key) missing)}";
    };

  # The tests' throwaway key must never stand in for a real host's secrets.
  realSecretsCase =
    name: host:
    let
      files = [
        host.config.sops.defaultSopsFile
      ]
      ++ map (s: s.sopsFile) (lib.attrValues host.config.sops.secrets);
      stray = lib.filter (f: lib.hasInfix "/tests/" (toString f)) files;
    in
    {
      name = "${name} reads its secrets from secrets/, not tests/";
      ok =
        stray == [ ]
        && toString host.config.sops.defaultSopsFile == toString (../../secrets + "/${name}.yaml");
      detail = "files: ${toString (map toString files)}";
    };

  limitCase =
    name: host:
    let
      limit = host.config.boot.loader.systemd-boot.configurationLimit;
    in
    {
      name = "${name} caps its boot generations";
      ok = limit != null && limit <= 20;
      detail = "configurationLimit: ${builtins.toJSON limit}";
    };

  # The security settings that must hold on every real host.
  securityCase =
    name: host:
    let
      c = host.config;
      ssh = c.services.openssh;
      checks = {
        # NixOS adds root to the list itself, so it appears twice.
        "nix trusted-users" = lib.unique c.nix.settings.trusted-users == [ "root" ];
        "nix require-sigs" = c.nix.settings.require-sigs == true;
        "nix allowed-users" =
          c.nix.settings.allowed-users == [
            "root"
            "@wheel"
          ]
          ++ import ../../modules/nixos/login-users.nix;
        "ssh PasswordAuthentication" = ssh.settings.PasswordAuthentication == false;
        "ssh KbdInteractiveAuthentication" = ssh.settings.KbdInteractiveAuthentication == false;
        "ssh PermitRootLogin" = ssh.settings.PermitRootLogin == "no";
        "ssh AuthenticationMethods" = ssh.settings.AuthenticationMethods == "publickey";
        "ssh AllowUsers" = ssh.settings.AllowUsers == [ "captain" ];
        "ssh authorizedKeysInHomedir" = ssh.authorizedKeysInHomedir == false;
        "firewall enable" = c.networking.firewall.enable == true;
        "firewall filterForward" = c.networking.firewall.filterForward == true;
        "nftables enable" = c.networking.nftables.enable == true;
      };
      wrong = lib.attrNames (lib.filterAttrs (_: ok: !ok) checks);
    in
    {
      name = "${name} keeps its security settings";
      ok = wrong == [ ];
      detail = "wrong: ${toString wrong}";
    };

  cases = [
    (mkCase "dcyclops passes" hosts.dcyclops [ ] null)
    (mkCase "tcyclops passes" hosts.tcyclops [ ] null)

    (mkCase "duplicate container address" d [
      { containers.dup = container "10.233.0.2" 3001; }
    ] "unique localAddress")
    (mkCase "container address outside the subnet" d [
      { containers.out = container "10.234.0.9" 3001; }
    ] "unique localAddress")
    (mkCase "container address is the host's" d [
      { containers.out = container "10.233.0.1" 3001; }
    ] "unique localAddress")
    (mkCase "container address with a prefix length" d [
      { containers.out = container "10.233.0.9/24" 3001; }
    ] "unique localAddress")
    (mkCase "container uid shared" d [
      { containers.dup = container "10.233.0.9" 3000; }
    ] "UIDs and GIDs must be unique")
    (mkCase "container with a --private- flag" d [
      { containers.technitium.extraFlags = [ "--private-users-ownership=chown" ]; }
    ] "would give the container host privileges")
    (mkCase "container without a private network" d [
      { containers.technitium.privateNetwork = lib.mkForce false; }
    ] "would give the container host privileges")
    (mkCase "container with a macvlan" d [
      { containers.technitium.macvlans = [ "eth0" ]; }
    ] "would give the container host privileges")
    (mkCase "container on a bridge" d [
      { containers.technitium.hostBridge = "br0"; }
    ] "would give the container host privileges")
    (mkCase "container with an extra capability" d [
      { containers.technitium.additionalCapabilities = [ "CAP_NET_ADMIN" ]; }
    ] "would give the container host privileges")
    (mkCase "container with a --network- flag" d [
      { containers.technitium.extraFlags = [ "--network-macvlan=eth0" ]; }
    ] "would give the container host privileges")

    (mkCase "container with privateUsers no" d [
      { containers.technitium.privateUsers = lib.mkForce "no"; }
    ] "containers.technitium.privateUsers")
    (mkCase "container with an interface" d [
      { containers.technitium.interfaces = [ "eth0" ]; }
    ] "containers.technitium.interfaces")
    (mkCase "container with an extra veth" d [
      { containers.technitium.extraVeths.ve-x = { }; }
    ] "containers.technitium.extraVeths")
    (mkCase "container with a --capability flag" d [
      { containers.technitium.extraFlags = [ "--capability=all" ]; }
    ] "containers.technitium.extraFlags")
    (mkCase "container with several flags in one entry" d [
      { containers.technitium.extraFlags = [ "--bind=/:/x --capability=all" ]; }
    ] "containers.technitium.extraFlags")
    (mkCase "container with enableTun" d [
      { containers.technitium.enableTun = true; }
    ] "containers.technitium.enableTun")
    (mkCase "container with an allowed device" d [
      {
        containers.technitium.allowedDevices = [
          {
            node = "/dev/kvm";
            modifier = "rw";
          }
        ];
      }
    ] "containers.technitium.allowedDevices")
    (mkCase "container with a bind mount" d [
      { containers.technitium.bindMounts."/x".hostPath = "/"; }
    ] "containers.technitium.bindMounts")
    (mkCase "container with a forwarded port" d [
      {
        containers.technitium.forwardPorts = [
          {
            hostPort = 8080;
            containerPort = 80;
          }
        ];
      }
    ] "containers.technitium.forwardPorts")
    (mkCase "host without filterForward" d [
      { networking.firewall.filterForward = lib.mkForce false; }
    ] "filterForward")
    (mkCase "host without nftables" d [
      {
        networking.nftables.enable = lib.mkForce false;
        networking.firewall.filterForward = lib.mkForce false;
      }
    ] "networking.nftables.enable")
    (mkCase "container with a data dir and a credential passes" d [
      {
        containers.web = container "10.233.0.20" 3001 // {
          dataDir = "/var/lib/web";
        };
      }
    ] null)

    (mkCase "container name with an underscore" d [
      { containers.bad_name = container "10.233.0.21" 3002; }
    ] "must match [a-z][a-z0-9-]*")
    (mkCase "container with a relative dataDir" d [
      {
        containers.web = container "10.233.0.20" 3001 // {
          dataDir = "var/lib/web";
        };
      }
    ] "containers.web.dataDir must be")
    (mkCase "container with a ':' in its dataDir" d [
      {
        containers.web = container "10.233.0.20" 3001 // {
          dataDir = "/a:b";
        };
      }
    ] "containers.web.dataDir must be")
    (mkCase "container with a '..' in its dataDir" d [
      {
        containers.web = container "10.233.0.20" 3001 // {
          dataDir = "/a/../b";
        };
      }
    ] "containers.web.dataDir must be")
    (mkCase "container with a trailing slash in its dataDir" d [
      {
        containers.web = container "10.233.0.20" 3001 // {
          dataDir = "/a/";
        };
      }
    ] "containers.web.dataDir must be")
    (mkCase "container named after an existing host group" d [
      {
        users.groups.shared.members = [ "captain" ];
        containers.shared = container "10.233.0.22" 3003;
      }
    ] "containers.shared: the host already has")

    (mkCase "captain without an SSH key" d [
      { users.users.captain.openssh.authorizedKeys.keys = lib.mkForce [ ]; }
    ] "Add an SSH public key")

    (mkCase "captain without a password hash" d [
      { users.users.captain.hashedPassword = lib.mkForce null; }
    ] "just set-password captain")
    (mkCase "riley with a sha512 hash" d [
      { users.users.riley.hashedPassword = lib.mkForce "$6$salt$hash"; }
    ] "just set-password riley")
    (mkCase "both logins without a hash" d [
      {
        users.users.captain.hashedPassword = lib.mkForce null;
        users.users.riley.hashedPassword = lib.mkForce "";
      }
    ] "just set-password captain', run 'just set-password riley")

    (secretsCase "dcyclops" hosts.dcyclops)
    (secretsCase "tcyclops" hosts.tcyclops)
    (realSecretsCase "dcyclops" hosts.dcyclops)
    (realSecretsCase "tcyclops" hosts.tcyclops)

    (securityCase "dcyclops" hosts.dcyclops)
    (securityCase "tcyclops" hosts.tcyclops)

    (limitCase "dcyclops" hosts.dcyclops)
    (limitCase "tcyclops" hosts.tcyclops)

    (mkCase "technitium's LAN address not on an interface" d [
      { containers.technitium.lan.address = lib.mkForce "172.16.9.9"; }
    ] "containers.technitium.lan.address")
    (mkCase "container with LAN options and no localAddress" d [
      {
        containers.web = {
          uid = 3001;
          config = { };
          lan = {
            hostNumber = 20;
            ports = [ { port = 8080; } ];
          };
        };
      }
    ] "Give each container in `containers` a unique localAddress")
    (mkCase "container hostNumber shared" d [
      {
        containers.web = container "10.233.0.20" 3001 // {
          lan.hostNumber = 3;
        };
      }
    ] "share lan.hostNumber")
    (mkCase "container hostNumber equal to the host's" d [
      { containers.technitium.lan.hostNumber = lib.mkForce 2; }
    ] "is the host's own or the gateway's")
    (uidRangeCase 2999)
    (uidRangeCase 4000)
    (mkCase "allowFrom naming a missing container" d [
      { containers.technitium.config.containerFirewall.allowFrom.missing = [ 80 ]; }
    ] "allowFrom")
  ];

  # The type rejects it, so there is no assertion to read. Reading the option throws instead.
  uidRangeCase =
    uid:
    let
      evaluates =
        u:
        (builtins.tryEval
          (d.extendModules { modules = [ { containers.out = container "10.233.0.9" u; } ]; })
          .config.containers.out.uid
        ).success;
    in
    {
      name = "container uid ${toString uid} outside 3000-3999";
      ok = evaluates 3001 && !evaluates uid;
      detail = "evaluated without an error";
    };

  bad = lib.filter (c: !c.ok) cases;

in
assert lib.assertMsg (bad == [ ]) ''
  Eval test cases failed:
  ${lib.concatMapStringsSep "\n" (c: "  ${c.name}: failing assertions ${c.detail}") bad}
'';
pkgs.runCommand "eval-tests" { } ''
  echo ${lib.escapeShellArg (lib.concatMapStringsSep "\n" (c: "ok: ${c.name}") cases)}
  touch $out
''
