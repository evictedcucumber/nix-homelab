# Boots a real host's kernel, initrd and stage 2, but not its bootloader, which QEMU skips.
{
  # The host's modules set nixpkgs options.
  node.pkgsReadOnly = false;

  nodes.machine =
    { lib, ... }:
    {
      # Boot is all this checks, and they're slow without KVM.
      containers = {
        technitium.autoStart = false;
      };
      # The test driver sets root's.
      users.users.root.hashedPassword = lib.mkForce null;
      virtualisation = {
        memorySize = 2048;
        cores = 4;
      };
    };

  testScript = ''
    machine.wait_for_unit("multi-user.target")
    # One call per unit: with several, is-active succeeds if any one is active.
    machine.succeed("systemctl is-active sshd.service")
    machine.succeed("systemctl is-active nftables.service")
    # The kernel autoloads kvm_amd or kvm_intel when the CPU has the extension.
    machine.succeed("! grep -qwE 'svm|vmx' /proc/cpuinfo || test -c /dev/kvm")
    # The test VM doesn't mount the media array, so its mountpoint must be locked.
    machine.succeed("test -d /srv/media")
    machine.fail("touch /srv/media/x")
    # Only the host's users may use the Nix daemon, and riley's home-manager needs it.
    machine.wait_for_unit("home-manager-riley.service")
    machine.succeed("runuser -u riley -- nix store info --store daemon")
    machine.fail("runuser -u nobody -- nix store info --store daemon")
  '';
}
