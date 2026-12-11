# Hyper-V VMs

`just vm ...` and `just iso` build and manage the VMs `dcyclops` and `dev` on
the Windows PC, and need the control node described in [Machines](hosts.md#machines) and
[PowerShell 7](manual-setup.md#powershell-7). The network they sit on is in
[networking.md](networking.md). The steps for a first install are in
[`manual-setup.md`](manual-setup.md#install-a-vm).

## Disks

`dcyclops` gets a system disk and two data disks mirrored (RAID 1) into one array mounted at
`/srv/media`, writable by the `media` group. Sizes and the volume layout are in
`modules/nixos/hyperv-lvm.nix` and `scripts/hyper-v/create-nix-vm.ps1`. All disks are
dynamic VHDX files.

**A reinstall or rebuild wipes every disk, including the media mirror.** A rebuild makes
fresh disks.

## Files

The ISO goes in your Windows Downloads folder, or in `iso_dir` (a variable at the top of the
`justfile`) if set. The VM's files go in its folder under `E:\Hyper-V VMs`, the path set as
`$VMPath` in `scripts/hyper-v/create-nix-vm.ps1`.

## The install ISO

The ISO installs the SSH key from `modules/nixos/common.nix`, but sets no passwords: those
arrive when you [push the key](manual-setup.md#push-the-key-and-deploy). It **wipes the VM's disks with no prompt**, so attach it
only to its own VM.

## Changing the disk layout

A deploy can't change a VM's disk layout, and disko only applies sizes at install. A VM
installed before a layout change in `modules/nixos/hyperv-lvm.nix` must be reinstalled from
a new ISO before its next deploy, or it won't find its disks on reboot. Reinstalling wipes
the disk. Growing a volume can be done by hand on the host instead, for example
`sudo lvextend -r -L 64G vg0/nix`.

## Rebuild, destroy and compact

`just vm rebuild` and `destroy` delete the VM's data, so they ask you to confirm first.
`compact`, `allowlist` and `forwarding` are described in the comments above the `_vm-*`
recipes in the `justfile`: `allowlist` re-resolves the internet allowlist
([Internet access](networking.md#internet-access)), and `forwarding` is in
[networking.md](networking.md). After a reinstall,
[push the key before anything else](networking.md#ssh-host-keys). Extra flags after
`just vm create <vm>` go to `scripts/hyper-v/create-nix-vm.ps1`; see
`Get-Help scripts/hyper-v/create-nix-vm.ps1 -Full`.

The `pre-os-install` checkpoint, taken before each install, is permanent on purpose: don't
delete it. `just vm destroy` removes it along with the VM.

## The dev desktop

`dev` is a temporary XFCE desktop with Firefox and a terminal, for trying services on
`dcyclops` from another machine on its network:

```bash
just vm create dev
```

Open `[nix] dev` in Hyper-V Manager. It installs itself, then starts. It logs in as `root`,
which has no password. It uses `dcyclops`'s Technitium for DNS (see
[networking.md](networking.md)), so name lookups fail unless `dcyclops` is running. Firefox
trusts the Let's Encrypt staging roots while `dcyclops` uses [staging](containers.md#certificate). It has no SSH and isn't managed by `just deploy`.

Run `pq-check` in its terminal to test every [post-quantum](post-quantum.md) channel of
`dcyclops` and list what is still classical; `pq-check -h` explains the output.

Add a tool for the current shell with `nix shell nixpkgs#<package>`. Packages download
through Technitium's DNS, and go when the VM does.

To turn it off and delete it, with its folder under `E:\Hyper-V VMs` and its ISO:

```bash
just vm destroy dev
```
