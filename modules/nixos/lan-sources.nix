# The only networks that reach the hosts' services: the LAN, and WSL on the control node. The
# Hyper-V port ACLs in scripts/hyper-v/create-nix-vm.ps1 hard-code the same ranges.
[
  "192.168.1.0/24"
  "172.16.0.0/12"
]
