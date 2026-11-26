# Hosts

## Machines

| Machine         | What it is                      | Where it runs                  | Role                                          |
| --------------- | ------------------------------- | ------------------------------ | --------------------------------------------- |
| Control node    | NixOS-WSL, or a NixOS machine   | Windows PC, or a separate PC   | Runs `just`, builds, signs and deploys, and holds the keys |
| Windows PC      | Windows with Hyper-V            | On its own                     | Hosts the three VMs below                     |
| `tcyclops`      | Hyper-V VM                      | Windows PC                     | Long-lived test VM                            |
| `dcyclops`      | Hyper-V VM                      | Windows PC                     | Throwaway dev VM, rebuilt whenever needed     |
| `dev`           | Hyper-V VM                      | Windows PC                     | Temporary desktop for trying `dcyclops`       |

A physical production host, `cyclops`, is planned and will be added later. To add a host,
see [adding-a-host.md](adding-a-host.md). The VMs are described in [vms.md](vms.md).

The control node's own configuration isn't in this repo. The Hyper-V recipes and reaching
the VMs need NixOS-WSL on the Windows PC, because the VMs sit on internal Hyper-V switches
behind its NAT. A standalone NixOS control node can't manage any host yet.

These VMs mirror the Debian `tcyclops` and `dcyclops` from the `homelab` repo and
run alongside them. Both labs use the same FQDNs, and only the Hyper-V VM names differ:

| Debian VM name               | Nix VM name                        |
| ---------------------------- | ---------------------------------- |
| `tcyclops.homelab.zezura.cc` | `[nix] tcyclops.homelab.zezura.cc` |
| `dcyclops.homelab.zezura.cc` | `[nix] dcyclops.homelab.zezura.cc` |

## Repository layout

| Path              | Purpose                                                                  |
| ----------------- | ------------------------------------------------------------------------ |
| `flake.nix`       | Hosts, install ISOs, dev shell, formatter and checks                     |
| `hosts/<name>/`   | Per-host configuration                                                   |
| `modules/nixos/`  | Config shared between hosts, and the unattended installer                |
| `modules/containers/` | The container framework, the in-container modules, and each container |
| `home/`           | Home Manager config for each user                                        |
| `scripts/`        | `deploy.sh`, `secrets.sh`, `check-secrets.sh`, and Hyper-V network and VM setup |
| `secrets/`        | Per-host sops files holding the service passwords                        |
| `users/`          | Login password hashes, one `<user>.hash` each, created by `just set-password` |
| `keys/`           | Public halves of the deploy signing keys                                 |
| `treefmt.nix`     | Formatters and linters run by `nix fmt`                                  |
| `justfile`        | Common commands                                                          |
| `docs/`           | How each part works, and the manual setup checklist                      |

## Working on a host

### Users

| User      | UID and GID | Sudo               | Login                               |
| --------- | ----------- | ------------------ | ----------------------------------- |
| `captain` | 1000        | Yes, with password | SSH key, or password at the console |
| `riley`   | 2000        | No                 | Password at the console only        |

`root` still exists, because NixOS needs it, but its password is locked (`!`) and its SSH
login is off. Passwords come from [`users/<name>.hash`](secrets.md#secrets-and-passwords), and
`users.mutableUsers = false` makes every activation reset them, so `passwd` changes don't
last. Use `sudo` from `captain` instead. Emergency mode needs the
root password, so it won't open. To recover from a bad deploy, boot an earlier
generation from the boot menu.

SSH only accepts public keys, and only for `captain`. Keys must be set in
`modules/nixos/common.nix`, because `sshd` ignores `~/.ssh/authorized_keys`. Forwarding
and tunnels are off, so `ssh -L`, `-R`, `-D` and `-A` won't work. To give `riley` SSH
access, add a key for that user and add `riley` to `AllowUsers`. Sessions whose client
stops responding to keepalives are closed after about 10 minutes (`ClientAliveInterval`
600 times `ClientAliveCountMax` 1). Idle but responsive sessions stay open. New SSH
connections from one address are limited to a burst of 5, then one every 2 seconds (30 a
minute), and the rest are dropped.

Home Manager manages each user's environment, and deploys with the system. Put settings
for everyone in `home/common.nix`, and for one user in `home/<user>.nix`. Packages in
`home.packages` go to that user only, so use them rather than the system list where you
can. Set `home.stateVersion` once and leave it. A file Home Manager needs to replace is
renamed with `.hm-bak`, replacing an older backup. If a deploy fails on `home-manager-<user>.service`, check
`journalctl -u home-manager-<user>`. The login users are listed in
`modules/nixos/login-users.nix`, which Home Manager, the `media` group, the Nix daemon's
allowed users and the password-hash check all use. A new user also needs an account in
`modules/nixos/common.nix` and a `home/<user>.nix`.

`modules/nixos/firewall.nix` drops everything in, out and forwarded except inbound SSH
and outbound NTP, NTS and DNS over TLS, plus their replies, and the HTTPS the certificate
issuing needs (see [Certificate](containers.md#certificate)). Hosts can't start any other
outbound connection, so everything reaches them by `just deploy` from the control node. IPv6 is off,
and hosts don't answer ping. A host can also connect to its own [containers](containers.md#containers),
and forwards inbound DNS and web traffic for its extra addresses to
[Technitium](containers.md#technitium-dns-server) and
[Nginx Proxy Manager](containers.md#nginx-proxy-manager).

DNS goes from `systemd-resolved` to `dnsdist`, which sends it over TLS to Cloudflare, or
to Quad9 while Cloudflare is down, and returns to Cloudflare when it recovers. There's no
plain DNS fallback, and the firewall blocks outbound port 53. `chrony` uses
`time.cloudflare.com` over NTS. Containers don't use it: they resolve through
[Technitium](containers.md#technitium-dns-server).

### Logs

Logs stay on the host, so root on a host can erase that host's logs, and anything that wipes
the host takes them too. Their size is limited, so they can't fill the disk:

| Log | Limit |
| --- | --- |
| Host journal | 2 GB, 1 month |
| Each container's journal | 256 MB, 1 month |
| `wtmp`, `btmp` | Monthly with one old copy, rotated by `logrotate` |

`logrotate` runs hourly on each host and in each container, and `modules/nixos/log-retention.nix`
turns it on and sets the journal limits.
