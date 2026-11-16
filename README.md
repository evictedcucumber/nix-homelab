# nix-homelab

NixOS homelab managed with a Nix flake, and deployed over SSH from the control node.

## Machines

| Machine         | What it is                      | Where it runs                  | Role                                          |
| --------------- | ------------------------------- | ------------------------------ | --------------------------------------------- |
| Control node    | NixOS-WSL, or a NixOS machine   | Windows PC, or a separate PC   | Runs `just`, builds, signs and deploys, and holds the keys |
| Windows PC      | Windows with Hyper-V            | On its own                     | Hosts the three VMs below                     |
| `tcyclops`      | Hyper-V VM                      | Windows PC                     | Long-lived test VM                            |
| `dcyclops`      | Hyper-V VM                      | Windows PC                     | Throwaway dev VM, rebuilt whenever needed     |
| `dev`           | Hyper-V VM                      | Windows PC                     | Temporary desktop for testing `dcyclops`      |

A physical production host, `cyclops`, is planned and will be added later.

The control node's own configuration isn't in this repo. The Hyper-V recipes and reaching the VMs need NixOS-WSL
on that PC, because the VMs sit on internal Hyper-V switches behind its NAT. A standalone
NixOS control node can't manage any host yet. Each manual step says where it runs, in
[`docs/manual-setup.md`](docs/manual-setup.md).

These VMs mirror the Debian `tcyclops` and `dcyclops` from the `homelab` repo and
run alongside them. Both labs use the same FQDNs, and only the Hyper-V VM names differ:

| Debian VM name               | Nix VM name                        |
| ---------------------------- | ---------------------------------- |
| `tcyclops.homelab.zezura.cc` | `[nix] tcyclops.homelab.zezura.cc` |
| `dcyclops.homelab.zezura.cc` | `[nix] dcyclops.homelab.zezura.cc` |

## Layout

| Path              | Purpose                                                                  |
| ----------------- | ------------------------------------------------------------------------ |
| `flake.nix`       | Hosts, install ISOs, dev shell, formatter and checks                     |
| `hosts/<name>/`   | Per-host configuration                                                   |
| `modules/nixos/`  | Config shared between hosts, and the unattended installer                |
| `modules/containers/` | The container framework, the in-container modules, and each container |
| `home/`           | Home Manager config for each user                                        |
| `scripts/`        | `deploy.sh`, `secrets.sh`, `check-secrets.sh`, the test runner, and Hyper-V network and VM setup |
| `secrets/`        | Per-host sops files holding the service passwords                        |
| `users/`          | Login password hashes, one `<user>.hash` each, created by `just set-password` |
| `keys/`           | Public halves of the deploy signing keys                                 |
| `tests/`          | NixOS tests, run by `just test`                                          |
| `treefmt.nix`     | Formatters and linters run by `nix fmt`                                  |
| `justfile`        | Common commands                                                          |
| `docs/`           | How each part works, and the manual setup checklist                      |

On a new machine, start with [`docs/manual-setup.md`](docs/manual-setup.md): passwords, keys,
backups and installs. The hosts fail to evaluate until `users/captain.hash` and
`users/riley.hash` exist.

## Development

Enter the dev shell, which provides `just`, `lefthook`, `nixos-rebuild`, the `nixd`
language server, `sops`, `age`, `ssh-to-age`, `mkpasswd` and the formatters, and installs
the Git pre-commit hook:

```bash
nix develop
```

With [direnv](https://direnv.net), run `direnv allow` once and it loads
automatically.

The pre-commit hook checks the staged files with the same formatters and linters
as `just fmt`. It rejects the commit if anything fails. If a formatter rewrites a
file, `git add` it and commit again.

Run `just` to list the recipes:

| Recipe                                 | What it does                                 |
| -------------------------------------- | -------------------------------------------- |
| `just fmt`                             | Format and lint with nixfmt, deadnix, statix |
| `just pre-commit`                      | Run the pre-commit checks on every file      |
| `just check`                           | Check formatting and evaluate every host     |
| `just test [names]`                    | Run the tests a change can affect            |
| `just update [input]`                  | Update flake inputs                          |
| `just build <host>`                    | Build a host's system without activating it  |
| `just set-password <user>`             | Write a login password's hash to `users/`    |
| `just secrets-init <host>`             | Create a host's secrets file, never replacing |
| `just secrets-rekey <host>`            | Encrypt a host's secrets for its SSH host key |
| `just signing-key`                     | Create the deploy signing key if missing     |
| `just vulnix <host>`                   | Scan a host's closure for known CVEs         |
| `just deploy <host>`                   | Build and activate, offering a needed reboot |
| `just deploy-test <host>`              | Same, but revert on the host's next reboot   |
| `just reboot <host>`                   | Reboot the host, after a `sudo` prompt       |
| `just iso <vm> [dir]`                  | Build a VM's unattended-install ISO † |
| `just vm create <vm> [flags]`          | Build a VM's ISO, then create and start it † |
| `just vm rebuild <vm>`                 | Recreate `dcyclops` or `dev` from a new ISO † |
| `just vm destroy <vm>`                 | Remove `dcyclops` or `dev` with its disks and ISO † |
| `just vm compact <vm>`                 | Trim a VM, then shrink its VHDX files † |
| `just vm forwarding <enable\|disable>` | Turn Windows forwarding to the VM networks on or off † |
| `just hardware-config <host>`          | Fetch a host's generated hardware config     |
| `just clean`                           | Remove `result` links                        |

† Needs a NixOS-WSL control node on the Hyper-V PC (`just iso` only when `dir` is left
out). So does any recipe that connects to `tcyclops` or `dcyclops`. Everything else works
from either kind of control node.

Recipes that connect to a host log in as `captain` at the address `scripts/deploy.sh` knows
for it, so add a new host there first. Flakes only see files tracked by git,
so `git add` new files before building.

SSH connections from `just` offer only the private key
`~/.ssh/nix-homelab-control-node.key`, which matches the public key in
`modules/nixos/common.nix`.

Deploy changes to a VM first:

```bash
just deploy tcyclops
```

A deploy checks SSH first, then builds on the control node, signs the closure with the deploy key, and
copies it as `captain`. It prints what changed from the running system, then activates with
`nixos-rebuild --store-path`, which asks for `captain`'s sudo password once and uses it for
both the profile update and the activation. The hosts set `max-jobs = 0`, so any build
started on one fails, including `nixos-rebuild` or `nix-shell` run there.

### Signing key

Only root is a trusted Nix user on the hosts, so `captain` can add a store path only if it
is signed by a key in `trusted-public-keys`. The key is `nix-homelab-1`: its private half
is `~/.config/nix-homelab/signing.key` and its public half is committed as
`keys/nix-homelab-signing.pub`. A second, backup key `nix-homelab-2` is trusted as well,
with its public half in `keys/nix-homelab-signing-backup.pub`. Its private half is kept
offline only (password manager), never on the control node.

`just signing-key` creates the private key if it is missing, and never overwrites it. It
then rewrites the public file from it. Anyone holding the private key can have a host
accept any closure. For creating and backing up the keys, and recovering when one is lost
or leaked, see [`docs/manual-setup.md`](docs/manual-setup.md#deploy-signing-key).

### Vulnerability scan

`just vulnix <host>` builds the host's system closure here and scans it with
[vulnix](https://github.com/nix-community/vulnix), which downloads the NVD feed, so it
runs on the control node and never on a host. vulnix exits 2 when it reports
vulnerabilities, and the recipe then prints a note instead of looking like a crash.

To accept a finding, add it to `vulnix-whitelist.toml`, with a reason:

```toml
["openssl-3.0.0"]
cve = ["CVE-2024-0000"]
comment = "not reachable from the network"
```

`vulnix --write-whitelist FILE` can generate entries from the current findings.

## Setting up hosts

The steps for each host are in [`docs/manual-setup.md`](docs/manual-setup.md#3-per-host): installing a
VM, rekeying its secrets and deploying.

The ISO installs the SSH key from `modules/nixos/common.nix`, which is the only way in over
SSH, and sets the user passwords from `users/<name>.hash` for the VM's console. Each VM is
Generation 2, with nested virtualization and every integration service on, and the guest
runs the Hyper-V daemons. The script stops if any of that isn't in place.

`tcyclops` and `dcyclops` each get a 512 GB system disk for the OS, configuration and
service data, and two 8 TB data disks mirrored (RAID 1) into one 8 TB array mounted at
`/srv/media` for images, videos, ISOs and other large files. Members of the `media` group
(`captain` and `riley`) can write there, and a degraded array shows in the journal from `mdadm`. All
disks are dynamic VHDX files, so they only take the space the guest has written. The script
adds missing data disks to an existing VM, never resizes its system disk, and stops if the VM
has any other disk attached.

The ISO goes in your Windows Downloads folder, or in `iso_dir` if set. The VM's disks,
configuration and checkpoints all go in its folder under `E:\Hyper-V VMs`, and the script
stops if an existing VM has any of them elsewhere. The folder is the VM's name without the
brackets, such as `nix tcyclops.homelab.zezura.cc`, because PowerShell reads brackets as
wildcards.

The ISO **wipes the VM's disks with no prompt**, then reboots into the installed system. It
refuses to run in any VM but its own, which it knows by the Hyper-V name above.

The ISO contains the system as it was when built, and a deploy updates it from there. A
deploy can't change a VM's disk layout. A VM installed before a layout change in
`modules/nixos/hyperv-lvm.nix` must be reinstalled from a new ISO before its next deploy, or
it won't find its disks on reboot. Reinstalling wipes the disk. `just vm rebuild dcyclops`
throws `dcyclops` away and reinstalls it, and is refused for `tcyclops`.

## Documentation

| Doc                                          | Covers                                             |
| -------------------------------------------- | -------------------------------------------------- |
| [`manual-setup.md`](docs/manual-setup.md)    | The setup steps only a person can do               |
| [`networking.md`](docs/networking.md)        | Firewall, DNS, time and service addresses          |
| [`hosts.md`](docs/hosts.md)                  | Users, SSH and logs                                |
| [`containers.md`](docs/containers.md)        | The container framework and Technitium DNS Server  |
| [`secrets.md`](docs/secrets.md)              | Service secrets and login passwords                |
| [`packages.md`](docs/packages.md)            | Adding packages, and taking one from stable        |
| [`testing.md`](docs/testing.md)              | What the tests cover and how to run them           |
