# nix-homelab

NixOS homelab managed with a Nix flake, and deployed over SSH from the control node.

## Install

On a new machine, follow [`docs/manual-setup.md`](docs/manual-setup.md): passwords, keys,
backups and installs. A host fails to evaluate until its secrets file holds the login
passwords.

## Build

Enter the dev shell, which provides the [tools](docs/manual-setup.md#dev-shell) and installs the
Git pre-commit hook:

```bash
nix develop
```

With [direnv](https://direnv.net), run `direnv allow` once and it loads automatically.
Flakes only see files tracked by git, so `git add` new files before building.

## Usage

Run `just` to list the recipes:

| Recipe                                 | What it does                                 |
| -------------------------------------- | -------------------------------------------- |
| `just fmt`                             | Run every formatter and linter in `treefmt.nix` |
| `just pre-commit`                      | Run the pre-commit checks on every file      |
| `just check`                           | Run `nix flake check`                        |
| `just update [input]`                  | Update flake inputs                          |
| `just build <host>`                    | Build a host's system without activating it  |
| `just set-password <host> <user>`      | Set a login password in a host's secrets file |
| `just secrets-init <host>`             | Create a host's secrets file, never replacing |
| `just secrets-keygen <host>`           | Make a host's age key, once per host         |
| `just secrets-push <host>`             | Pin a host's SSH key and install its age key there |
| `just signing-key`                     | Create the deploy signing key if missing     |
| `just harden-keys`                     | Make the control node's keys readable only by you |
| `just vulnix <host>`                   | Scan a host's closure for known CVEs         |
| `just deploy <host>`                   | Build and activate, offering a needed reboot |
| `just deploy-test <host>`              | Same, but revert on the host's next reboot   |
| `just reboot <host>`                   | Reboot the host, after a `sudo` prompt       |
| `just status`                          | Check each host's SSH, drift, failed units and certificate |
| `just iso <vm> [dir]`                  | Build a VM's unattended-install ISO † |
| `just vm create <vm> [flags]`          | Build a VM's ISO, then create and start it † |
| `just vm rebuild <vm>`                 | Recreate `dcyclops` or `dev` from a new ISO † |
| `just vm destroy <vm>`                 | Remove `dcyclops` or `dev` with its disks and ISO † |
| `just vm compact dcyclops`             | Trim the VM, then shrink its VHDX files † |
| `just vm allowlist dcyclops`           | Re-resolve and reapply the VM's internet allowlist † |
| `just vm forwarding <enable\|disable>` | Turn Windows forwarding to the VM networks on or off † |
| `just clean`                           | Remove `result` links                        |

† Needs a NixOS-WSL control node on the Hyper-V PC (`just iso` only when `dir` is left
out). So does any recipe that connects to `dcyclops`.

Deploy changes to a VM first:

```bash
just deploy dcyclops
```

## Documentation

| Doc                                              | Covers                                                    |
| ------------------------------------------------ | --------------------------------------------------------- |
| [`manual-setup.md`](docs/manual-setup.md)        | The setup steps only a person can do, and the dev shell   |
| [`hosts.md`](docs/hosts.md)                      | Machines, repo layout, users, SSH, firewall, DNS and logs |
| [`adding-a-host.md`](docs/adding-a-host.md)      | Everything a new host needs                               |
| [`deploy.md`](docs/deploy.md)                    | What a deploy does, and SSH and signing                   |
| [`vms.md`](docs/vms.md)                          | Hyper-V VMs: disks, the install ISO, rebuild and compact  |
| [`networking.md`](docs/networking.md)            | Hyper-V networks, SSH host keys and service addresses     |
| [`containers.md`](docs/containers.md)            | Container framework, Technitium and Caddy                 |
| [`secrets.md`](docs/secrets.md)                  | Service secrets and login passwords                       |
| [`packages.md`](docs/packages.md)                | Adding packages, and taking one from stable               |
| [`checks.md`](docs/checks.md)                    | `just check`, pre-commit checks and the vulnerability scan |
| [`post-quantum.md`](docs/post-quantum.md)        | What uses post-quantum crypto, and what is still waiting   |
