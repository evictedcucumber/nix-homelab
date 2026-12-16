# What every managed host gets. The Hyper-V, installer and per-container modules stay out.
{
  imports = [
    ./cadvisor.nix
    ./common.nix
    ./dns.nix
    ./firewall.nix
    ./home-manager.nix
    ./lan.nix
    ./log-retention.nix
    ./minimal.nix
    ./secrets.nix
  ];
}
