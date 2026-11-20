{
  pkgs,
  hostModules,
  sops-nix,
}:
let
  # For modules that take secrets, which the hosts' real keys can't decrypt in a VM.
  secrets.imports = [
    sops-nix.nixosModules.sops
    ./secrets
  ];
  boot = host: {
    imports = [ ./boot.nix ];
    name = "boot-${host}";
    nodes.machine.imports = hostModules host;
    defaults.imports = [
      ./secrets
      ./secrets/users.nix
    ];
  };
in
builtins.mapAttrs
  (
    _: module:
    pkgs.testers.runNixOSTest {
      imports = [ module ];
      # Containers restart forever, so a broken one would otherwise never fail its test.
      globalTimeout = 300;
    }
  )
  {
    container-isolation = {
      imports = [ ./nspawn/container-isolation.nix ];
      defaults = secrets;
    };
    lan = {
      imports = [ ./nspawn/lan.nix ];
      defaults = secrets;
    };
    technitium = {
      imports = [ ./nspawn/technitium.nix ];
      defaults = secrets;
    };
    ssh-limit = ./ssh-limit.nix;
    nix-signing = {
      imports = [ ./nix-signing.nix ];
      defaults.imports = [ ./secrets/users.nix ];
    };
    boot-dcyclops = boot "dcyclops";
    boot-tcyclops = boot "tcyclops";
  }
