# Nginx Proxy Manager in a container, with its proxy and admin ports on an address of its own on
# the host's network. Left at its defaults, apart from the initial admin login.
{ config, my-nixpkgs, ... }:
let
  credential = "nginx-proxy-manager-admin-password";
  dataDir = "/var/lib/nginx-proxy-manager";
in
{
  imports = [
    ../framework
    ./certificate.nix
  ];

  containers.proxy = {
    localAddress = "10.233.0.3";
    uid = 3001;
    inherit dataDir;
    credentials = [ credential ];
    lan.hostNumber = 101;
    lan.ports = [
      { port = 80; }
      { port = 81; }
      { port = 443; }
    ];

    specialArgs = { inherit dataDir; };

    config = {
      imports = [
        my-nixpkgs.nixosModules.nginx-proxy-manager
        ./settings.nix
      ];

      services.nginx-proxy-manager = {
        enable = true;
        openFirewall = true;
        # The data directory belongs to the framework's user.
        user = "proxy";
        group = "proxy";
        initialAdmin = {
          # It logs in by email, so the lifepod username becomes an address.
          email = "lifepod@${config.networking.domain}";
          passwordFile = "/run/credentials/@system/${credential}";
        };
      };
    };
  };
}
