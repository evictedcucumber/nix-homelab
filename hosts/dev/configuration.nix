# Throwaway desktop for testing services on dcyclops's network. Root logs in by itself and
# has no password, so this must never be deployed anywhere it can be reached.
{
  dcyclops,
  lib,
  pkgs,
  ...
}:
{
  imports = [
    ../../modules/nixos/hyperv.nix
    ../../modules/nixos/lan.nix
  ];

  hyperv.diskGiB.main = 16;

  disko.devices.disk.main.content.partitions.root = {
    size = "100%";
    content = {
      type = "filesystem";
      format = "ext4";
      mountpoint = "/";
    };
  };

  lan = {
    inherit (dcyclops.lan) prefix;
    hostNumber = 254;
  };
  networking.nameservers = [ dcyclops.containers.technitium.lan.address ];

  users.users.root.hashedPassword = "";

  # `nix shell nixpkgs#<package>`, with nixpkgs pinned to this flake's version.
  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];

  # LightDM's autologin refuses root, so a console login starts the desktop instead.
  services.getty.autologinUser = "root";
  environment.loginShellInit = ''
    if [ "$(tty)" = /dev/tty1 ]; then exec startxfce4; fi
  '';

  services.xserver = {
    enable = true;
    desktopManager.xfce = {
      enable = true;
      enableScreensaver = false;
    };
    displayManager.startx.enable = true;
  };

  programs.firefox = {
    enable = true;
    # DNS over HTTPS would bypass Technitium.
    policies.DNSOverHTTPS = {
      Enabled = false;
      Locked = true;
    };
    # So dcyclops's proxied sites open without a warning. Firefox has its own store, and takes
    # one certificate per file.
    policies.Certificates.Install = lib.optionals dcyclops.certificate.staging (
      map (root: "${root}") (import ../../modules/letsencrypt-staging-roots)
    );
  };

  environment.systemPackages = [
    pkgs.curl
    pkgs.dnsutils
    (pkgs.writeShellApplication {
      name = "pq-check";
      runtimeInputs = [
        pkgs.curl
        pkgs.gnutls
        pkgs.openssh
        pkgs.openssl
      ];
      runtimeEnv = {
        PQ_HOST = "${dcyclops.lan.prefix}.${toString dcyclops.lan.hostNumber}";
        PQ_PROXY = dcyclops.containers.proxy.lan.address;
        PQ_DNS = dcyclops.containers.technitium.lan.address;
        PQ_DOMAIN = dcyclops.networking.domain;
        PQ_CA_FILE = lib.optionalString dcyclops.certificate.staging (
          pkgs.concatText "letsencrypt-staging-roots.pem" (import ../../modules/letsencrypt-staging-roots)
        );
        PQ_ACME_HOST = builtins.elemAt (lib.splitString "/" dcyclops.security.acme.defaults.server) 2;
        PQ_NIX_KEYS = toString (lib.unique dcyclops.nix.settings.trusted-public-keys);
        PQ_SOPS_CONFIG = "${../../.sops.yaml}";
      };
      text = builtins.readFile ./pq-check.sh;
    })
  ];
}
