# Hyper-V VMs

`just vm ...` and `just iso` build and manage the VMs `dcyclops` and `dev` on
the Windows PC, and need NixOS-WSL (see [Machines](hosts.md#machines)) and
[PowerShell 7](manual-setup.md#powershell-7). The network they sit on is in
[networking.md](networking.md). The steps for a first install are in
[`manual-setup.md`](manual-setup.md#install-a-vm).

Each VM is Generation 2, with nested virtualization and every integration service on, and
the guest runs the Hyper-V daemons. The script stops if any of that isn't in place.

## Disks

`dcyclops` gets a system disk and two data disks mirrored (RAID 1) into one array mounted at
`/srv/media`, writable by the `media` group. Sizes and the volume layout are in
`modules/nixos/hyperv-lvm.nix` and `scripts/hyper-v/create-nix-vm.ps1`. All disks are
dynamic VHDX files.

**A reinstall or rebuild wipes every disk, including the media mirror.** A rebuild makes
fresh disks. The mirror is created with `--assume-clean`, so on reused VHDX files
(`-Reinstall`) its halves may differ until a `check` or `repair` run.

## Files

The ISO goes in your Windows Downloads folder, or in `iso_dir` if set. Hyper-V can't attach
an ISO from a network share or from inside WSL, so `just vm create` refuses one there. The VM's disks,
configuration and checkpoints all go in its folder under `E:\Hyper-V VMs`, and the script
stops if an existing VM has any of them elsewhere. The folder is the VM's name without the
brackets, such as `nix dcyclops.homelab.zezura.cc`, because PowerShell reads brackets as
wildcards.

## The install ISO

The ISO installs the SSH key from `modules/nixos/common.nix`, but sets no passwords: those
arrive with `just secrets-push`. It **wipes the VM's disks with no prompt**, then powers the
VM off, and `just vm create` detaches it and starts the VM from its disk. The ISO refuses to
run in any VM but its own, or on a disk whose size isn't `hyperv.diskGiB`, which must match
`$VMConfigs` in `scripts/hyper-v/create-nix-vm.ps1`.

## Changing the disk layout

A deploy can't change a VM's disk layout, and disko only applies sizes at install. A VM
installed before a layout change in `modules/nixos/hyperv-lvm.nix` must be reinstalled from
a new ISO before its next deploy, or it won't find its disks on reboot. Reinstalling wipes
the disk. Growing a volume can be done by hand on the host instead, for example
`sudo lvextend -r -L 64G vg0/nix`.

## Rebuild, destroy and compact

`just vm rebuild`, `destroy` and `compact` are described in the comments above the `_vm-*`
recipes in the `justfile`; `compact` only accepts `dcyclops`. After a reinstall,
[push the key before anything else](networking.md#ssh-host-keys). Extra flags after
`just vm create <vm>` go to `scripts/hyper-v/create-nix-vm.ps1`; see
`Get-Help scripts/hyper-v/create-nix-vm.ps1 -Full`.

## The dev desktop

`dev` is a temporary XFCE desktop with Firefox and a terminal, for trying services on
`dcyclops` from another machine on its network:

```bash
just vm create dev
```

Open `[nix] dev` in Hyper-V Manager. It installs itself, powers off, and `just vm create`
then detaches the ISO and starts it. It logs in as `root`, which has no password. It's at
`172.16.1.254`, and uses Technitium on `172.16.1.100` for DNS, so name lookups fail unless
`dcyclops` is running. Firefox trusts the Let's Encrypt staging roots while `dcyclops` uses
[staging](containers.md#certificate). It has no SSH and isn't managed by `just deploy`.

Run `pq-check` in its terminal to test every [post-quantum](post-quantum.md) channel of
`dcyclops` and list what is still classical; `pq-check -h` explains the output.

Add a tool for the current shell with `nix shell nixpkgs#<package>`. Packages download
through Technitium's DNS, and go when the VM does.

To turn it off and delete it, with its folder under `E:\Hyper-V VMs` and its ISO:

```bash
just vm destroy dev
```
