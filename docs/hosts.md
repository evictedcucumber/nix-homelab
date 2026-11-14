# Working on a host

## Users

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
stops responding close after 10 minutes, and more than 30 new SSH connections a minute
from one address are dropped.

Home Manager manages each user's environment, and deploys with the system. Put settings
for everyone in `home/common.nix`, and for one user in `home/<user>.nix`. Packages in
`home.packages` go to that user only, so use them rather than the system list where you
can. Set `home.stateVersion` once and leave it. A file Home Manager needs to replace is
renamed with `.hm-bak`. If a deploy fails on `home-manager-<user>.service`, check
`journalctl -u home-manager-<user>`. A new user also needs adding to the list in
`modules/nixos/home-manager.nix`.

`modules/nixos/firewall.nix` drops everything in, out and forwarded except inbound SSH
and outbound NTP, NTS and DNS over TLS, plus their replies. Hosts can't start any other
outbound connection, so everything reaches them by `just deploy` from the control node. IPv6 is off,
and hosts don't answer ping. A host can also connect to its own [containers](containers.md#containers),
and forwards inbound DNS and web traffic for one extra address to [Pi-hole](containers.md#pi-hole).

DNS goes from `systemd-resolved` to `dnsdist`, which sends it over TLS to Cloudflare, or
to Quad9 while Cloudflare is down, and returns to Cloudflare when it recovers. There's no
plain DNS fallback, and the firewall blocks outbound port 53. `chrony` uses
`time.cloudflare.com` over NTS.

## Logs

Logs stay on the host, so root on a host can erase that host's logs, and anything that wipes
the host takes them too. Their size is limited, so they can't fill the disk:

| Log | Limit |
| --- | --- |
| Host journal | 2 GB, 1 month |
| Each container's journal | 256 MB, 1 month |
| `wtmp`, `btmp` | Monthly with one old copy, rotated by `logrotate` |
| Pi-hole's `/var/log/pihole` | `logrotate`, by date from nixpkgs, and sooner at 100 MB for `pihole.log` or 50 MB for `FTL.log` and `webserver.log` |

`logrotate` runs hourly on each host and in each container, and `modules/nixos/log-retention.nix`
turns it on and sets the journal limits.
