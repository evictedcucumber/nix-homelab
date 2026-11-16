# Manual setup

Everything only a person can do: passwords, keys, backups and installs. Work
down the list. The [README](../README.md) and the docs beside this one explain how each part
works.

Commands run from the repo root, in the dev shell, on the control node unless a step says
otherwise. Each step starts with **On:**, naming where it runs:

| Where            | What it is                                                                      |
| ---------------- | ------------------------------------------------------------------------------- |
| **Control node** | Where you run `just`, build, sign and deploy, and where the keys live. Either NixOS-WSL on the Windows PC, or a separate NixOS machine |
| **Windows**      | The Windows PC with Hyper-V: a UAC prompt, or Hyper-V Manager                    |
| **Host**         | A shell on the host: SSH in as `captain` from the control node, or its console    |
| **Host console** | A VM's console in Hyper-V Manager                                                |

**(NixOS-WSL)** marks control-node steps that only work from NixOS-WSL on the Hyper-V PC.
A standalone NixOS control node can't manage any host yet. Hosts have no `nixos-rebuild`
and can't build, so never run a build on one.

## Back these up

| Secret                       | Path, on the control node                                  | Keep it                              |
| ---------------------------- | ---------------------------------------------------------- | ------------------------------------ |
| Admin age key                | `~/.config/sops/age/keys.txt`                              | Password manager                     |
| Control-node SSH key         | `~/.ssh/nix-homelab-control-node.key`                      | Password manager, passphrase set     |
| Main deploy signing key      | `~/.config/nix-homelab/signing.key`                        | Password manager                     |
| Backup deploy signing key    | Not on the control node                                    | Password manager only, never on disk |
| Login and service passwords  | `users/*.hash` (public), `secrets/<host>.yaml` (encrypted) | In git, and the passwords in the password manager |

## 1. Control node, once

The control node's own setup. Its NixOS configuration isn't in this repo.

### Nix settings for the tests

**On:** control node.

Flakes must be enabled before `nix develop` works, and the nspawn tests of `just test`
need the other settings. Add them to the control node's own NixOS configuration, then run
`sudo nixos-rebuild switch` there:

```nix
nix.settings = {
  experimental-features = [ "nix-command" "flakes" "auto-allocate-uids" ];
  auto-allocate-uids = true;
  system-features = [ "nixos-test" "benchmark" "big-parallel" "kvm" "uid-range" ];
};
```

### Dev shell

**On:** control node.

Needs flakes, enabled by the [Nix settings](#nix-settings-for-the-tests) above.

```bash
nix develop
```

It provides `just`, `sops`, `age`, `ssh-to-age`, `mkpasswd` and the formatters, and
installs the Git pre-commit hook. With [direnv](https://direnv.net), run `direnv allow`
once instead and it loads automatically.

### Control-node SSH key

**On:** control node.

`just` offers only this key, and its public half in `modules/nixos/common.nix` is the only
way in over SSH. It is also baked into the install ISO.

```bash
ssh-keygen -t ed25519 -f ~/.ssh/nix-homelab-control-node.key -C nix-homelab-control-node
```

Give it a passphrase. To add one to an existing key:

```bash
ssh-keygen -p -f ~/.ssh/nix-homelab-control-node.key
```

Back the private key up.

### Admin age key

**On:** control node.

Edits secrets. Its public half is the first recipient in `.sops.yaml`
(`age1h2xv8av7hpl4y0kyuq2yup24unl29ch8dvzpa4mamwe4vpe22pjsa8e6u3`). Restore the file from
your backup on a new machine:

```bash
mkdir -p ~/.config/sops/age
```

Copy the backup to `~/.config/sops/age/keys.txt`. Back it up whenever it changes. See
[Admin age key lost](#admin-age-key-lost) if there is no backup.

### Deploy signing key

**On:** control node.

Hosts accept a closure only if a trusted key signed it. `just signing-key` creates the main
key `nix-homelab-1` if it is missing, never overwrites it, and writes its public half:

```bash
just signing-key
```

The private half is `~/.config/nix-homelab/signing.key`, the public half is
`keys/nix-homelab-signing.pub`. Commit the public file. Back the private key up off this
machine, because anyone holding it can have a host accept any closure.

The backup key `nix-homelab-2` is trusted too, and its public half is
`keys/nix-homelab-signing-backup.pub`. Keep its private half offline only, in the password
manager, never on the control node. To replace it with `nix-homelab-3`:

```bash
nix key generate-secret --key-name nix-homelab-3
```

Store that offline, swap `keys/nix-homelab-signing-backup.pub` for its public half
(`nix key convert-secret-to-public`), commit and deploy.

## 2. Repo, once

### Login passwords

**On:** control node.

The hosts fail to evaluate until `users/captain.hash` and `users/riley.hash` exist. The
directory is created by the first run. Each run asks twice for a password of 15 or more
characters with upper case, lower case, a digit and a symbol, and writes a yescrypt hash:

```bash
just set-password captain
```

```bash
just set-password riley
```

The hashes are public because the repo is, so anyone can guess the password offline. Use a
long random password from a password manager, and keep it there. Flakes only see tracked
files:

```bash
git add users/captain.hash users/riley.hash
```

Commit them. Run `just set-password <user>` again to change one, then deploy.

## 3. Per host

### Service secrets

**On:** control node.

If `secrets/<host>.yaml` is missing, create it with a random Technitium admin
password, encrypted for the admin key only. It never replaces a file. `secrets/tcyclops.yaml` and
`secrets/dcyclops.yaml` already exist.

```bash
just secrets-init <host>
```

### Install a VM

Do this once per VM, on the Hyper-V PC, from NixOS-WSL. The ISO installs the SSH key from
`modules/nixos/common.nix`, and sets the console passwords from `users/<name>.hash`, so do
[Login passwords](#login-passwords) first.

1. **On:** control node (NixOS-WSL), then Windows. Build the ISO, then create and start the
   VM. Approve the UAC prompt on the Windows desktop, because the scripts in
   `scripts/hyper-v/` need administrator rights:

   ```bash
   just vm create tcyclops
   ```

   The ISO **wipes the disk with no prompt**. It only checks that it runs under Hyper-V, so
   attach it only to its own VM, never to a Debian one. The ISO goes in your Windows
   Downloads folder. To put it elsewhere on a Windows drive:
   `just iso_dir=/mnt/e/isos vm create tcyclops`. Pass `-Force` or `-Reinstall` after the VM
   name for those script options.

2. **On:** control node (NixOS-WSL), then Windows. Enable forwarding on the new switches,
   with another UAC prompt:

   ```bash
   just vm forwarding enable
   ```

3. [Rekey and deploy](#rekey-and-deploy).

To throw away `dcyclops` and start again, which is refused for `tcyclops`, run this on the
control node (NixOS-WSL), then Windows:

```bash
just vm rebuild dcyclops
```

A VM installed before a layout change in `modules/nixos/hyperv-lvm.nix` must be reinstalled
from a new ISO before its next deploy.

### Rekey and deploy

**On:** control node, except the fingerprint check, which is on the host console. Rekeying
or deploying to `tcyclops` or `dcyclops` needs NixOS-WSL.

A new install has a new SSH host key, so it can't decrypt `secrets/<host>.yaml` yet, and
its Technitium container keeps restarting until you rekey. `just deploy`
refuses until it is done. Do this after every install, including `just vm rebuild`:

```bash
just secrets-rekey tcyclops
```

It fetches the host's public key over SSH and shows its fingerprint. On the host console,
run `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` and compare, because a first
connection can't prove whose key it is. Then deploy:

```bash
just deploy tcyclops
```

Commit the changed `.sops.yaml` and `secrets/<host>.yaml`. Deploy later changes to a VM
first.

### Move an existing host here

**On:** control node, except steps 4 and 7.

Run the steps on the control node, except steps 4 and 7, which are on the host console, in
this order. Steps 2 and 5 need NixOS-WSL for a VM.

1. Run `just set-password` for `captain` and `riley`, and commit. Evaluation fails without
   them.
2. `just secrets-rekey <host>`, then commit.
3. A host that ran Pi-hole has no `technitium-admin-password` yet, and Technitium won't
   start without it. Add the key with `sops secrets/<host>.yaml`, as a random password, and
   commit.
4. **On:** host. `sudo systemctl stop container@pihole`. The old container may keep running
   and hold the `10.233.0.2` route that Technitium needs.
5. `just deploy <host>`. The sudo prompt wants `captain`'s old password, because nothing is
   activated yet. Technitium replaces Pi-hole, so DNS drops briefly.
6. Afterwards, the Technitium admin password is the sops one, and `captain`'s sudo
   password is the one from `users/captain.hash`.
7. **On:** host. Delete what Pi-hole left, which is now unused:
   `sudo rm -r /var/lib/pihole /var/lib/nixos-containers/pihole`.

## 4. Recurring

| When                              | Where                                       | Do                                                                |
| --------------------------------- | ------------------------------------------- | ----------------------------------------------------------------- |
| After a NixOS-WSL restart         | Control node (NixOS-WSL), then Windows      | `just vm forwarding enable`, because Windows resets forwarding on the WSL adapter |
| Changing a login password         | Control node                                | `just set-password <user>`, commit, deploy                        |
| Changing a service password       | Control node                                | [Edit the secrets](#service-passwords), deploy                    |
| After reinstalling a host         | Control node, and host console              | [Rekey and deploy](#rekey-and-deploy)                             |
| After a compromise                | Control node                                | [Rotate the secrets](#after-a-compromise)                         |

### Service passwords

**On:** control node.

The only key is `technitium-admin-password`. Edit or read it with sops:

```bash
sops secrets/dcyclops.yaml
```

```bash
sops -d --extract '["technitium-admin-password"]' secrets/dcyclops.yaml
```

Technitium only reads it on its first start, so rotate it in this order: change the
password in the web interface, logged in with the old one, then put the new one in sops and
deploy. If `technitium-dns-server-settings` already failed on a mismatch, fix it and run
`sudo nixos-container run technitium -- systemctl restart technitium-dns-server-settings`
on the host.

Never keep a decrypted file in the repo. `.gitignore` blocks the usual names (`*.dec`,
`*.decrypted`, `keys.txt`).

### After a compromise

**On:** control node.

Rekeying doesn't change the values, and the old ciphertext stays in git history. After
reinstalling a compromised host, or if a key leaked, rekey, then change the values with
`sops secrets/<host>.yaml` and deploy. If the backup signing key was used on an untrusted
machine or leaked, replace it as in [Deploy signing key](#deploy-signing-key).

## 5. Recovery

### Main signing key leaked or lost

**On:** control node.

The backup key lets you deploy and replace it:

1. Move the old main key aside, run `just signing-key`, and commit the new
   `keys/nix-homelab-signing.pub`. The old public key is now gone from the config.
2. Restore the backup key's private half to a temporary file and deploy to every host
   signed by it. The hosts still trust the backup key, and the deploy delivers the new main
   key. Delete the temporary file afterwards:

   ```bash
   NIX_HOMELAB_SIGNING_KEY=/path/to/backup.key just deploy <host>
   ```

3. If the backup key was used on an untrusted machine, or leaked itself, make
   `nix-homelab-3` as in [Deploy signing key](#deploy-signing-key), and deploy again.

### Both signing keys lost

**On:** control node, then host console, as marked below.

Deploys fail with "lacks a signature by a trusted key", because the hosts trust only the old
public key. A normal deploy can't deliver the new key, so:

1. On the control node, move the old key aside, run `just signing-key`, and commit the new
   public file.
2. Build the host and copy its closure over as a file, then import it on the host as root,
   which needs no signature. The first three commands run on the control node, the rest
   on the host console:

   ```bash
   out=$(nix build --no-link --print-out-paths .#nixosConfigurations.<host>.config.system.build.toplevel)
   nix-store --export $(nix-store --query --requisites "$out") > closure.nar
   scp -i ~/.ssh/nix-homelab-control-node.key closure.nar captain@<address>:
   # on the host:
   sudo nix-store --import < closure.nar
   sudo nix-env -p /nix/var/nix/profiles/system --set <out>
   sudo <out>/bin/switch-to-configuration switch
   ```

   Later deploys work, since the host now trusts the new key. The `nix-signing` test
   covers a root import of an unsigned path; the copy and activation steps are untested.

### Admin age key lost

**On:** control node.

Nobody can edit the secrets. The only fix is a new key, new secrets files and new passwords
everywhere:

1. Make a new key, and back it up:

   ```bash
   age-keygen -o ~/.config/sops/age/keys.txt
   ```

2. Replace the admin recipient (the first one) in `.sops.yaml` with its public key.
3. Move the old `secrets/<host>.yaml` files aside and run `just secrets-init <host>` for
   each host.
4. [Rekey](#rekey-and-deploy) each host, then deploy.
