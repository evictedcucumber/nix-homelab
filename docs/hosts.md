# Hosts

## Machines

| Machine         | What it is                      | Where it runs                  | Role                                          |
| --------------- | ------------------------------- | ------------------------------ | --------------------------------------------- |
| Control node    | NixOS-WSL                       | Windows PC                     | Runs `just`, builds, signs and deploys, and holds the keys |
| Windows PC      | Windows with Hyper-V            | On its own                     | Hosts the two VMs below                       |
| `dcyclops`      | Hyper-V VM                      | Windows PC                     | Throwaway dev VM, rebuilt whenever needed     |
| `dev`           | Hyper-V VM                      | Windows PC                     | Temporary desktop for trying `dcyclops`       |

To add a host, see [adding-a-host.md](adding-a-host.md). The VMs are described in [vms.md](vms.md).

The control node's own configuration isn't in this repo. It has to be NixOS-WSL on the
Windows PC, because the VMs sit on internal Hyper-V switches behind its NAT. A standalone
NixOS control node can't manage any host yet.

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
a fresh host has none until you [push its age key](manual-setup.md#push-the-key-and-deploy). `passwd` changes
don't last, so change a password with `just set-password`. Use `sudo` from `captain`, which
asks for the password. To recover from a bad deploy, boot an earlier generation from the
boot menu.

SSH only accepts public keys, only for `captain`, and only from the ranges in
`modules/nixos/lan-sources.nix`. Keys must be set in
`modules/nixos/common.nix`, because `sshd` ignores `~/.ssh/authorized_keys`. Forwarding
and tunnels are off, so `ssh -L`, `-R`, `-D` and `-A` won't work. To give `riley` SSH
access, add a key for that user and add `riley` to `AllowUsers`.

The login users are listed in `modules/nixos/login-users.nix`. Home Manager manages each user's environment, and deploys with the system. Put settings
for everyone in `home/common.nix`, and for one user in `home/<user>.nix`. A new user also
needs an account in `modules/nixos/common.nix`.

`dcyclops` reaches only a short allowlist of internet endpoints
([Internet access](networking.md#internet-access)), so build on the control node and use
`just deploy`.
