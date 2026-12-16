# nix-homelab

NixOS homelab managed with a Nix flake, and deployed over SSH from the control node.

- Hosts and Hyper-V VMs defined in one flake, each with an unattended-install ISO
- Deploys signed from the control node, with SSH host keys pinned per host
- Secrets and login password hashes encrypted with sops and per-host age keys
- Post-quantum SSH, age and TLS wherever the software allows
- Containerised Technitium DNS, Caddy proxy with Let's Encrypt certificates, and Prometheus and Grafana monitoring

## Services

On the LAN, with the host's Technitium as your DNS server:

- Technitium dashboard: <https://technitium.homelab.zezura.cc>
- Technitium DNS over HTTPS: <https://dns.homelab.zezura.cc/dns-query> (DNS over TLS on
  `dns.homelab.zezura.cc:853`)
- Grafana: <https://grafana.homelab.zezura.cc>
- Pocket ID: <https://id.homelab.zezura.cc>

## Install

On a new machine, follow [`docs/manual-setup.md`](docs/manual-setup.md): passwords, keys,
backups and installs. A host fails to evaluate until its secrets file holds the login
passwords.

## Build

Enter the dev shell, which provides the tools and installs the Git pre-commit hook:

```bash
nix develop
```

With [direnv](https://direnv.net), run `direnv allow` once and it loads automatically.
Flakes only see files tracked by git, so `git add` new files before building.

## Usage

Run `just` to list the recipes. The `vm` recipes, `just iso` (unless you pass a directory)
and any recipe that connects to `dcyclops` need a NixOS-WSL control node on the Hyper-V PC.

Deploy changes to a VM first:

```bash
just deploy dcyclops
```

Run `just check` before you commit, `just status` to see whether the hosts match the repo, and `just wait <host>` after a deploy or reboot to see that every service started.

## Documentation

- [`docs/manual-setup.md`](docs/manual-setup.md): the setup steps only a person can do
- [`docs/hosts.md`](docs/hosts.md): machines, users and SSH
- [`docs/adding-a-host.md`](docs/adding-a-host.md): what a new host needs
- [`docs/vms.md`](docs/vms.md): Hyper-V VMs, the install ISO and the dev desktop
- [`docs/networking.md`](docs/networking.md): Hyper-V networks and service addresses
- [`docs/containers.md`](docs/containers.md): adding a container, Technitium, Caddy, Prometheus and Grafana
- [`docs/secrets.md`](docs/secrets.md): where each secret lives
- [`docs/post-quantum.md`](docs/post-quantum.md): what is post-quantum, and what is waiting
