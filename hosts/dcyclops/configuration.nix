{
  imports = [
    ../../modules/nixos/hyperv.nix
    ../../modules/nixos/hyperv-lvm.nix
  ];

  lan.prefix = "172.16.1";

  # Reinstalled many times a day, which would soon reach Let's Encrypt's limits.
  certificate.staging = true;
}
