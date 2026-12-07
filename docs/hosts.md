# Hosts

## Machines

| Machine         | What it is                      | Where it runs                  | Role                                          |
| --------------- | ------------------------------- | ------------------------------ | --------------------------------------------- |
| Control node    | NixOS-WSL, or a NixOS machine   | Windows PC, or a separate PC   | Runs `just`, builds, signs and deploys, and holds the keys |
| Windows PC      | Windows with Hyper-V            | On its own                     | Hosts the two VMs below                       |
| `dcyclops`      | Hyper-V VM                      | Windows PC                     | Throwaway dev VM, rebuilt whenever needed     |
| `dev`           | Hyper-V VM                      | Windows PC                     | Temporary desktop for trying `dcyclops`       |

To add a host, see [adding-a-host.md](adding-a-host.md). The VMs are described in [vms.md](vms.md).

The control node's own configuration isn't in this repo. The Hyper-V recipes and reaching
the VMs need NixOS-WSL on the Windows PC, because the VMs sit on internal Hyper-V switches
behind its NAT. A standalone NixOS control node can't manage any host yet.

`dcyclops` mirrors the Debian VM of the same name from the `homelab` repo and runs
alongside it. Both labs use the same FQDN, and only the Hyper-V VM names differ:

| Debian VM name               | Nix VM name                        |
| ---------------------------- | ---------------------------------- |
| `dcyclops.homelab.zezura.cc` | `[nix] dcyclops.homelab.zezura.cc` |

## Working on a host

### Users

| User      | UID and GID | Sudo               | Login                               |
| --------- | ----------- | ------------------ | ----------------------------------- |
| `captain` | 1000        | Yes, with password | SSH key, or password at the console |
| `riley`   | 2000        | No                 | Password at the console only        |

`root` still exists, because NixOS needs it, but its password is locked (`!`) and its SSH
login is off. Passwords come from [`secrets/<host>.yaml`](secrets.md#secrets-and-passwords), so
a fresh host has none until `just secrets-push` installs its age key.
`users.mutableUsers = false` makes every activation reset them, so `passwd` changes don't
last. Use `sudo` from `captain` instead, which asks for the password except for the one
command, `install-age-key`, that `just secrets-push` runs. Emergency mode needs the root
password, so it won't open. To recover from a bad deploy, boot an earlier
generation from the boot menu.

SSH only accepts public keys, and only for `captain`. Keys must be set in
`modules/nixos/common.nix`, because `sshd` ignores `~/.ssh/authorized_keys`. Forwarding
and tunnels are off, so `ssh -L`, `-R`, `-D` and `-A` won't work. To give `riley` SSH
access, add a key for that user and add `riley` to `AllowUsers`. Sessions whose client
stops responding to keepalives are closed after about 20 minutes (`ClientAliveInterval`
600, and a disconnect on timeout `ClientAliveCountMax` 1 + 1). Idle but responsive sessions stay open. New SSH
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

`modules/nixos/firewall.nix` drops everything in, out and forwarded except inbound SSH and
what the host needs for NTP, NTS, DNS over TLS and certificate issuing. Hosts can't start
other outbound connections, so everything reaches them by `just deploy`, which builds on the
control node (hosts set `max-jobs = 0`). DNS (`dnsdist`) and time (`chrony`, over NTS) use Cloudflare only,
and DNS uses post-quantum TLS only (see [post-quantum.md](post-quantum.md)). Logs stay on the host with size limits, set in
`modules/nixos/log-retention.nix`, so root on a host can erase that host's logs.
