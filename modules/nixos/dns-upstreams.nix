# In priority order. Shared by dns.nix, the firewall's allowlist and Technitium. The Hyper-V
# port ACLs in scripts/hyper-v/create-nix-vm.ps1 hard-code the same addresses.
[
  {
    address = "1.1.1.1";
    name = "one.one.one.one";
  }
  {
    address = "1.0.0.1";
    name = "one.one.one.one";
  }
]
