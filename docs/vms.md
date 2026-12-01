# Hyper-V VMs

`just vm ...` and `just iso` build and manage the VMs `dcyclops` and `dev` on
the Windows PC, and need NixOS-WSL (see [Machines](hosts.md#machines)) and
[PowerShell 7](manual-setup.md#powershell-7). The network they sit on is in
[networking.md](networking.md). The steps for a first install are in
[`manual-setup.md`](manual-setup.md#install-a-vm).

Each VM is Generation 2, with nested virtualization and every integration service on, and
the guest runs the Hyper-V daemons. The script stops if any of that isn't in place.

## Disks

`dcyclops` gets a 512 GB system disk for the OS, configuration and service data, and two
8 TiB data disks mirrored (RAID 1) into one 8 TiB array mounted at `/srv/media` for images,
videos, ISOs and other large files. Members of the `media` group (the login users) can
write there, and a degraded array shows in the journal from `mdadm`.
All disks are dynamic VHDX files, so they only take the space the guest has written.

The system disk is split into logical volumes in `modules/nixos/hyperv-lvm.nix`, with most
of the volume group left free for growing one later. `/nix` is 64G, and container data has
its own 32G at `/var/lib/container-data`.

A reinstall or rebuild wipes every disk, including the media mirror. The mirror is created
with `--assume-clean`, so on reused VHDX files (`-Reinstall`) its halves may differ until a
`check` or `repair` run. A rebuild makes fresh disks.

The script adds missing data disks to an existing VM, never resizes its system disk, and
stops if the VM has any other disk attached.

## Files

The ISO goes in your Windows Downloads folder, or in `iso_dir` if set. Hyper-V can't attach
an ISO from a network share or from inside WSL, so `just vm create` refuses one there. The VM's disks,
configuration and checkpoints all go in its folder under `E:\Hyper-V VMs`, and the script
stops if an existing VM has any of them elsewhere. The folder is the VM's name without the
brackets, such as `nix dcyclops.homelab.zezura.cc`, because PowerShell reads brackets as
wildcards.

## The install ISO

The ISO installs the SSH key from `modules/nixos/common.nix`, which is the only way in over
SSH, and sets the user passwords from `users/<name>.hash` for the VM's console. It
**wipes the VM's disks with no prompt**, then powers the VM off. `just vm create` waits for
that, detaches the ISO and starts the VM from its disk. If the install doesn't finish in
30 minutes, `just vm create` detaches the ISO and fails. The ISO refuses to run in any VM but its
own, which it knows by the Hyper-V name, and to wipe a disk whose size isn't the one in
`hyperv.diskGiB`. Keep those sizes in step with `$VMConfigs` in
`scripts/hyper-v/create-nix-vm.ps1`.

The ISO contains the system as it was when built, and a deploy updates it from there.

## Changing the disk layout

A deploy can't change a VM's disk layout, and disko only applies sizes at install. A VM
installed before a layout change in `modules/nixos/hyperv-lvm.nix` must be reinstalled from
a new ISO before its next deploy, or it won't find its disks on reboot. Reinstalling wipes
the disk.

The exception is growing a volume, which can be done by hand on the host. `/nix` was 14G
before it became 64G, so an older VM keeps 14G until it is reinstalled or grown:

```bash
sudo lvextend -r -L 64G vg0/nix
```

## Rebuild, destroy and compact

| Recipe                     | What it does                                       |
| -------------------------- | -------------------------------------------------- |
| `just vm rebuild dcyclops` | Throws `dcyclops` away and reinstalls it           |
| `just vm destroy <vm>`     | Removes `dcyclops` or `dev` with its disks and ISO |
| `just vm compact <vm>`     | Shrinks the VM's VHDX files                        |

After a reinstall, [push the key before anything else](networking.md#ssh-host-keys).

`compact` runs `fstrim` on the guest, asks for `captain`'s sudo password, then shuts the VM
down gracefully and compacts each disk. It refuses to compact if the VM doesn't stop within
5 minutes, and never powers it off. It starts the VM again afterwards. On a checkpointed
(differencing) disk, it only shrinks the checkpoint's difference, not the base disk, and
warns about it.

Extra flags after `just vm create <vm>` go to `scripts/hyper-v/create-nix-vm.ps1`.
`-Force` shuts a running VM down cleanly and powers it off only after 5 minutes. `-Reinstall`
reattaches the ISO. `-Destroy`, `-Compact`, `-Rebuild` and `-Reinstall` can't be combined.

## The dev desktop

`dev` is a temporary XFCE desktop with Firefox and a terminal, for trying services on
`dcyclops` from another machine on its network:

```bash
just vm create dev
```

Open `[nix] dev` in Hyper-V Manager. It installs itself, powers off, and `just vm create`
then detaches the ISO and starts it. It logs in as `root`, which has no password. It's at `172.16.1.254`, and uses Technitium on `172.16.1.100` for DNS, so
name lookups fail unless `dcyclops` is running. Firefox trusts the Let's Encrypt staging roots
while `dcyclops` uses [staging](containers.md#certificate). It has no SSH and isn't managed by
`just deploy`.

Add a tool for the current shell with `nix shell nixpkgs#<package>`. Packages download
through Technitium's DNS, and go when the VM does.

To turn it off and delete it, with its folder under `E:\Hyper-V VMs` and its ISO:

```bash
just vm destroy dev
```
