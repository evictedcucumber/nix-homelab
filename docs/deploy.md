# Deploying

```bash
just deploy dcyclops
```

Deploy changes to a VM first. `just deploy-test <host>` does the same but reverts on the
host's next reboot, to try a risky change. `just reboot <host>` reboots it, after a `sudo`
prompt.

A deploy:

1. Checks that SSH works, and that `secrets/<host>.yaml` is encrypted for the host's key,
   or refuses and names the recipe to run (see [secrets.md](secrets.md)).
2. Builds on the control node, signs the closure with the deploy key, and copies it as
   `captain`.
3. Prints what changed from the running system, and asks `Activate this on <host>? [y/N]`.
4. Activates with `nixos-rebuild --store-path`, which asks for `captain`'s sudo password
   once and uses it for both the profile update and the activation.
5. Offers a reboot if the host needs one for its new kernel or initrd.

The hosts set `max-jobs = 0`, so any build started on one fails, including `nixos-rebuild`
or `nix-shell` run there.

## Host address

`scripts/deploy.sh` derives a host's address from its `lan.prefix` with `nix eval`, and
every recipe that connects to a host uses it. A new host needs only its prefix: see
[adding-a-host.md](adding-a-host.md).

## SSH

Connections from `just` log in as `captain` and offer only the private key
`~/.ssh/nix-homelab-control-node.key`, which matches the public key in
`modules/nixos/common.nix`. Both are `ssh-mldsa44-ed25519`, and `just` offers, and the
hosts accept, only post-quantum key exchange. They give up after 10 seconds, drop a dead connection after
about a minute (`ServerAliveInterval=15` and `ServerAliveCountMax=3`), and share one
connection per host for a minute, so a deploy stays under the host's SSH rate limit. Host keys are checked
strictly: see [SSH host keys](networking.md#ssh-host-keys).

## Signing

Only root is a trusted Nix user on the hosts, so `captain` can add a store path only if a
key in `trusted-public-keys` signed it. Anyone holding the private key can have a host
accept any closure. Creating and backing up the keys, and recovering when one is lost or
leaked, are in [`manual-setup.md`](manual-setup.md#deploy-signing-key).
