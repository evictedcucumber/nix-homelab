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
| Admin age key                | `~/.config/sops/age/keys.txt`                              | Password manager                     |
| Host age keys                | `~/.config/nix-homelab/hosts/<host>.age`                   | Backup, encrypted for the admin key  |
| Control-node SSH key         | `~/.ssh/nix-homelab-control-node.key`                      | Password manager, passphrase set     |
| Main deploy signing key      | `~/.config/nix-homelab/signing.key`                        | Password manager                     |
| Backup deploy signing key    | Not on the control node                                    | Password manager only, never on disk |
| Login and service passwords  | `users/*.hash` (public), `secrets/<host>.yaml` (encrypted) | In git, and the passwords in the password manager |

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

`just vm`, and `just iso` without `iso_dir`, run PowerShell 7. Install it with winget, which
installs the MSIX package that the justfile looks for:

```powershell
winget install --id Microsoft.PowerShell --source winget
```

For the MSI install instead, pass its path, such as
`just pwsh="/mnt/c/Program Files/PowerShell/7/pwsh.exe" vm ...`.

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

If `secrets/<host>.yaml` is missing, create it, encrypted for the admin key only. It asks
twice for each service password, such as the Technitium and Nginx Proxy Manager admin
passwords, and for the Cloudflare API token, so generate them in
your password manager and keep them there. It never replaces a file. `secrets/tcyclops.yaml` and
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

   The ISO **wipes the disk with no prompt**, so attach it only to its own VM. It goes in
   your Windows Downloads folder. To put it elsewhere on a Windows drive:
   `just iso_dir=/mnt/e/isos vm create tcyclops`. If creating the VM fails, the script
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

### Push the key and deploy

**On:** control node, except the fingerprint check, which is on the host console. Pushing
or deploying to `tcyclops` or `dcyclops` needs NixOS-WSL.

A host decrypts `secrets/<host>.yaml` with its own age key. Make it once per host, then
commit `.sops.yaml` and `secrets/<host>.yaml` (if it exists). It refuses if the key file
exists:

```bash
just secrets-keygen tcyclops
```

A new install doesn't have the key, so push it after every install, including
`just vm rebuild`, and before any deploy, reboot or compact, which refuse a host whose SSH
key isn't pinned:

```bash
just secrets-push tcyclops
```

It shows the host's SSH key fingerprint. On the host console, run
`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` and compare, then answer yes to pin the
key. It then copies the age key to `/var/lib/sops-nix/key.txt` on the host, with one sudo
prompt. See [After a reinstall](secrets.md#secrets-and-passwords). Then deploy:

```bash
just deploy tcyclops
```

Deploy later changes to a VM first.

### Move an existing host here

**On:** control node.

For a host already installed from an earlier version of this repo, such as `tcyclops` or
`dcyclops` before the password and secrets changes: it has `captain`, accepts the control
node's SSH key, and has the current disk layout (see
[vms.md](vms.md#changing-the-disk-layout)). A host without those is reinstalled from the
ISO instead. Run the steps in this order. Steps 2 and 4 need NixOS-WSL for a VM.

1. Run `just set-password` for `captain` and `riley`, and commit. Evaluation fails without
   them.
2. `just secrets-keygen <host>`, commit, then `just secrets-push <host>`.
3. If `secrets/<host>.yaml` lacks `technitium-admin-password` or
   `nginx-proxy-manager-admin-password`, add each missing one with
   `sops secrets/<host>.yaml`, as a random password, and commit. The deploy fails without them.
4. `just deploy <host>`. The sudo prompt wants `captain`'s old password, because nothing is
   activated yet.
5. Afterwards, the Technitium and Nginx Proxy Manager admin passwords are the sops ones, and `captain`'s sudo
   password is the one from `users/captain.hash`.

## 4. Recurring

| When                              | Where                                       | Do                                                                |
| --------------------------------- | ------------------------------------------- | ----------------------------------------------------------------- |
| After a NixOS-WSL restart         | Control node (NixOS-WSL), then Windows      | `just vm forwarding enable`, [as explained here](networking.md)   |
| Changing a login password         | Control node                                | `just set-password <user>`, commit, deploy                        |
| Changing a service password       | Control node                                | [Edit the secrets](#service-passwords), deploy                    |
| After reinstalling a host         | Control node, and host console              | [Push the key and deploy](#push-the-key-and-deploy)               |
| After a compromise                | Control node                                | [Rotate the secrets](#after-a-compromise)                         |

### Service passwords

**On:** control node.

The keys are `technitium-admin-password` and `nginx-proxy-manager-admin-password`. Edit or
read them with sops:

```bash
sops secrets/dcyclops.yaml
```

```bash
sops -d --extract '["technitium-admin-password"]' secrets/dcyclops.yaml
```

Technitium and Nginx Proxy Manager only read theirs on their first start, so rotate in this
order: change the password in the web interface, logged in with the old one, then put the
new one in sops and deploy. If `technitium-dns-server-settings` already failed on a mismatch, fix it and run
`sudo nixos-container run technitium -- systemctl restart technitium-dns-server-settings`
on the host.

### After a compromise

**On:** control node.

Pushing the key doesn't change the values, and the old ciphertext stays in git history.
After reinstalling a compromised host, or if a key leaked, delete the host's key file in
`~/.config/nix-homelab/hosts/`, run `just secrets-keygen <host>`, commit, run
`just secrets-push <host>` and deploy. Then change the values with
`sops secrets/<host>.yaml` and deploy again. If the backup signing key was used on an untrusted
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

1. Make a new key, and back it up:

   ```bash
   age-keygen -o ~/.config/sops/age/keys.txt
   ```

2. Replace the admin recipient (the first one) in `.sops.yaml` with its public key.
3. Move the old `secrets/<host>.yaml` files aside and run `just secrets-init <host>` for
   each host.
4. The host key files are encrypted for the old admin key, so delete them and run
   `just secrets-keygen <host>` for each host, then commit.
5. [Push the key](#push-the-key-and-deploy) to each host, then deploy.
