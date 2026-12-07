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

**(NixOS-WSL)** marks control-node steps that only work from NixOS-WSL on the Hyper-V PC,
which is why a standalone NixOS control node can't manage any host yet. See
[Machines](hosts.md#machines).

## Back these up

| Secret                       | Path, on the control node                                  | Keep it                              |
| ---------------------------- | ---------------------------------------------------------- | ------------------------------------ |
| Admin age key                | `~/.config/sops/age/keys.txt`                              | Password manager, password set       |
| Host age keys                | `~/.config/nix-homelab/hosts/<host>.age`                   | Backup, encrypted for the admin key  |
| Control-node SSH key         | `~/.ssh/nix-homelab-control-node.key`                      | Password manager, passphrase set     |
| Main deploy signing key      | `~/.config/nix-homelab/signing.key`                        | Password manager                     |
| Backup deploy signing key    | Not on the control node                                    | Password manager only, never on disk |
| Login and service passwords  | `secrets/<host>.yaml` (encrypted)                          | In git, and the passwords in the password manager |

## 1. Control node, once

The control node's own setup, which isn't in this repo.

### Nix settings

**On:** control node.

Flakes must be enabled before `nix develop` works. Add this to the control node's own NixOS configuration, then run
`sudo nixos-rebuild switch` there:

```nix
nix.settings.experimental-features = [ "nix-command" "flakes" ];
```

### Dev shell

**On:** control node.

Needs flakes, enabled by the [Nix settings](#nix-settings) above.

```bash
nix develop
```

It provides `just`, `lefthook`, `nixos-rebuild`, the `nixd` language server, `sops`, `age`,
`mkpasswd`, `vulnix`, `yq` and the formatters, and installs the Git
[pre-commit hook](checks.md#pre-commit-checks). With [direnv](https://direnv.net), run `direnv allow`
once instead and it loads automatically.

### PowerShell 7

**On:** Windows.

`just vm`, and `just iso` without `iso_dir`, run PowerShell 7.3 or later. Install it with winget, which
installs the MSIX package that the justfile looks for:

```powershell
winget install --id Microsoft.PowerShell --source winget
```

For the MSI install instead, pass its path, such as
`just pwsh="/mnt/c/Program Files/PowerShell/7/pwsh.exe" vm ...`.

### Control-node SSH key

**On:** control node.

`just` offers only this key, and its public half in `modules/nixos/common.nix` is the only
way in over SSH. It is also baked into the install ISO. SSH and age use post-quantum hybrid
keys. Nix store signing (Ed25519) and password hashes (yescrypt) stay classical, because
neither has a post-quantum option.

```bash
ssh-keygen -t mldsa44-ed25519 -f ~/.ssh/nix-homelab-control-node.key -C nix-homelab-control-node
```

Give it a passphrase. To add one to an existing key:

```bash
ssh-keygen -p -f ~/.ssh/nix-homelab-control-node.key
```

Paste the contents of `~/.ssh/nix-homelab-control-node.key.pub` into captain's
`openssh.authorizedKeys.keys` in `modules/nixos/common.nix`. Evaluation fails until a key is
there. Back the private key up.

### Admin age key

**On:** control node.

Edits secrets. Its public half is the first recipient in `.sops.yaml`. The file is
encrypted with a password, which sops and the secrets recipes ask for each time they use it.
Make it once, so the key never touches the disk unencrypted:

```bash
mkdir -p ~/.config/sops/age
```

```bash
age-keygen -pq | age -p -a -o ~/.config/sops/age/keys.txt
```

It prints the public key. To print it again:

```bash
age -d ~/.config/sops/age/keys.txt | age-keygen -y
```

Back up the file and its password. On a new machine, copy the backup to
`~/.config/sops/age/keys.txt`. See [Admin age key lost](#admin-age-key-lost) if there is no
backup.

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

## 2. Per host

### Service secrets

**On:** control node.

If `secrets/<host>.yaml` is missing, create it, encrypted for the admin key, and for the
host's key too if `just secrets-keygen <host>` already ran. It asks
twice for the Technitium admin password, the Cloudflare API token and the `captain` and
`riley` login passwords. Generate them in your password manager and keep them there. A login
password needs 15 or more characters with upper case, lower case, a digit and a symbol, and is
stored as a yescrypt hash. It never replaces a file. `secrets/dcyclops.yaml` already exists.
A host fails to evaluate while its file lacks a login password.

```bash
just secrets-init <host>
```

To add or change a login password later, then commit and deploy:

```bash
just set-password <host> <user>
```

### Host age key

**On:** control node.

A host decrypts `secrets/<host>.yaml` with its own age key. Make it once per host. It refuses
if the key file exists:

```bash
just secrets-keygen dcyclops
```

Then commit `.sops.yaml` and `secrets/<host>.yaml`, before you build the ISO: the ISO installs the
secrets file as it is then, and a host whose file isn't encrypted for its key can't set its
login passwords after the push. `just iso` and `just vm create` refuse a file that isn't
encrypted for the host's key.

### Install a VM

Do this once per VM, on the Hyper-V PC, from NixOS-WSL. The ISO installs the SSH key from
`modules/nixos/common.nix`, but no login passwords: a fresh VM has none, even at the console,
until you [push the key](#push-the-key-and-deploy). Do [Service secrets](#service-secrets)
and the [host age key](#host-age-key) first, and commit them.

1. **On:** control node (NixOS-WSL), then Windows. Build the ISO, then create and start the
   VM. Approve the UAC prompt on the Windows desktop, because the scripts in
   `scripts/hyper-v/` need administrator rights:

   ```bash
   just vm create dcyclops
   ```

   The ISO **wipes the disk with no prompt**, so attach it only to its own VM. It goes in
   your Windows Downloads folder. To put it elsewhere on a Windows drive:
   `just iso_dir=/mnt/e/isos vm create dcyclops`. If creating the VM fails, the script
   removes what it created, so you can run it again. What the ISO and flags do is in
   [vms.md](vms.md#the-install-iso).

2. **On:** control node (NixOS-WSL), then Windows. Enable forwarding on the new switches,
   with another UAC prompt:

   ```bash
   just vm forwarding enable
   ```

3. [Push the key and deploy](#push-the-key-and-deploy).

To throw away `dcyclops` and start again, run `just vm rebuild dcyclops` on the control
node (NixOS-WSL), then Windows. See [vms.md](vms.md#rebuild-destroy-and-compact), and
[Changing the disk layout](vms.md#changing-the-disk-layout) for when a reinstall is needed.
A host installed from an earlier version of this repo is reinstalled the same way.

### Push the key and deploy

**On:** control node, except the fingerprint check, which is on the host console. Pushing
or deploying to `dcyclops` needs NixOS-WSL.

A new install doesn't have the key, so push it after every install, including
`just vm rebuild`, and before any deploy, reboot or compact, which refuse a host whose SSH
key isn't pinned:

```bash
just secrets-push dcyclops
```

It shows the host's SSH key fingerprint. On the host console, run
`ssh-keygen -lf /etc/ssh/ssh_host_mldsa44_ed25519_key.pub` and compare, then answer yes to pin the
key. It then installs the age key at `/var/lib/sops-nix/key.txt` on the host as `captain`,
with no sudo password, which sets the login passwords. If the host already has a key, push
refuses. A fresh install with no login password yet needs a reinstall (`just vm rebuild
dcyclops`) from an ISO built after the [host age key](#host-age-key). Otherwise remove
`/var/lib/sops-nix/key.txt` on the host with `sudo`, then push again. See
[After a reinstall](secrets.md#secrets-and-passwords). Then deploy:

```bash
just deploy dcyclops
```

Deploy later changes to a VM first.

## 3. Recurring

| When                              | Where                                       | Do                                                                |
| --------------------------------- | ------------------------------------------- | ----------------------------------------------------------------- |
| After a NixOS-WSL restart         | Control node (NixOS-WSL), then Windows      | `just vm forwarding enable`, [as explained here](networking.md)   |
| Changing a login password         | Control node                                | `just set-password <host> <user>`, commit, deploy                 |
| Changing a service password       | Control node                                | [Edit the secrets](#service-passwords), deploy                    |
| After reinstalling a host         | Control node, and host console              | [Push the key and deploy](#push-the-key-and-deploy)               |
| After a compromise                | Control node                                | [Rotate the secrets](#after-a-compromise)                         |

### Service passwords

**On:** control node.

The key is `technitium-admin-password`. Edit or read it with sops:

```bash
sops secrets/dcyclops.yaml
```

```bash
sops -d --extract '["technitium-admin-password"]' secrets/dcyclops.yaml
```

Technitium only reads it on its first start, so rotate in this
order: change the password in the web interface, logged in with the old one, then put the
new one in sops and deploy. If `technitium-dns-server-settings` already failed on a mismatch, fix it and run
`sudo nixos-container run technitium -- systemctl restart technitium-dns-server-settings`
on the host.

### After a compromise

**On:** control node.

Pushing the key doesn't change the values, and the old ciphertext stays in git history.
If a key leaked, or to reinstall a compromised host, delete the host's key file in
`~/.config/nix-homelab/hosts/`, run `just secrets-keygen <host>` and commit. Then reinstall with
`just vm rebuild <host>`, which builds a fresh ISO, run `just secrets-push <host>` and deploy.
Then change the values with
`sops secrets/<host>.yaml` and deploy again. If the backup signing key was used on an untrusted
machine or leaked, replace it as in [Deploy signing key](#deploy-signing-key).

## 4. Recovery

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
   which needs no signature. `<out>` is the store path the build prints. The first three
   commands run on the control node, the rest on the host console:

   ```bash
   nix build --no-link --print-out-paths .#nixosConfigurations.<host>.config.system.build.toplevel
   nix-store --export $(nix-store --query --requisites <out>) > closure.nar
   scp -i ~/.ssh/nix-homelab-control-node.key closure.nar captain@<address>:
   # on the host:
   sudo nix-store --import < closure.nar
   sudo nix-env -p /nix/var/nix/profiles/system --set <out>
   sudo <out>/bin/switch-to-configuration switch
   ```

   Later deploys work, since the host now trusts the new key.

### Admin age key lost

**On:** control node.

Nobody can edit the secrets. The only fix is a new key, new secrets files and new passwords
everywhere:

1. Make a new key with a password, as in [Admin age key](#admin-age-key), and back it up:

   ```bash
   age-keygen -pq | age -p -a -o ~/.config/sops/age/keys.txt
   ```

2. Replace the admin recipient (the first one) in `.sops.yaml` with its public key.
3. Move the old `secrets/<host>.yaml` files aside and run `just secrets-init <host>` for
   each host.
4. The host key files are encrypted for the old admin key, so delete them and run
   `just secrets-keygen <host>` for each host, then commit.
5. [Push the key](#push-the-key-and-deploy) to each host, then deploy.
