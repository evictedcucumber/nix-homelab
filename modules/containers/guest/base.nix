# Imported into every container: the defaults they all share.
{ ... }:
{
  imports = [
    ./firewall.nix
    ../../nixos/log-retention.nix
    ../../nixos/minimal.nix
  ];

  config.services.journald.settings.Journal.SystemMaxUse = "256M";
}
