# Adding a host

A checklist for a new Hyper-V VM, here called `<name>`. Grep for an existing host such as
`dcyclops` to find anything missed.

1. `flake.nix`: add `"<name>"` to `vmHosts`, which also adds its ISO.
2. `hosts/<name>/configuration.nix`: import `modules/nixos/hyperv.nix` and `hyperv-lvm.nix`
   as `hosts/dcyclops/` does, and set `lan.prefix`, such as `"172.16.2"`. `scripts/deploy.sh`
   derives the host's address from it. The prefix must be in a range listed in
   `modules/nixos/lan-sources.nix`, or the host's SSH and services refuse your connections. A host in another host's /24 also needs a free
   `lan.hostNumber`: the default `2` is `dcyclops`'s and `dev` uses `254`.
3. `.sops.yaml`: add a creation rule for `^secrets/<name>\.yaml$` like the others, then run
   `just secrets-init <name>`. Commit the file.
4. `justfile`: add the name to the `pattern=` of `_vm-create`, `_vm-compact` and
   `_vm-allowlist`, and of `_vm-rebuild` and `_vm-destroy` if the host is throwaway.
5. `scripts/hyper-v/create-nix-vm.ps1`: add the name to the `ValidateSet`, and copy an
   existing `$VMConfigs` entry. If the disk sizes differ from the other hosts', set
   `hyperv.diskGiB` to match. If it is a new switch, add its `vEthernet (<switch>)` adapter
   to `$LabAdapterAliases`.
6. `scripts/hyper-v/interface-forwarding.ps1`: if it is a new switch, add it to the
   `$SwitchName` `ValidateSet` and default, and its subnet to `$LabSubnets`.
7. [networking.md](networking.md) and [hosts.md](hosts.md): add the host to the tables.
8. `dev` takes `dcyclops`'s configuration (`vmDev` in `flake.nix`, as `specialArgs.dcyclops`),
   so renaming or removing `dcyclops` affects `dev`.
9. Install and deploy as in [manual-setup.md](manual-setup.md#install-a-vm).
