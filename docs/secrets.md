# Secrets and passwords

Nothing secret is in the Nix store as plaintext, and no password is set by hand.

| What | Where | How it reaches the host |
| --- | --- | --- |
| `captain` and `riley` login passwords | `secrets/<host>.yaml`, yescrypt hashes encrypted with sops | sops-nix decrypts them before the users are set up, for `hashedPasswordFile` |
| Technitium admin password | `secrets/<host>.yaml`, encrypted with sops | sops-nix decrypts it on the host, and a systemd credential carries it into its [container](containers.md#containers) |
| Cloudflare API token | `secrets/<host>.yaml`, encrypted with sops | sops-nix decrypts it on the host, and the [certificate](containers.md#certificate) issuing loads it |

**Keys.** Each host decrypts with its own age key, kept on the host in
`/var/lib/sops-nix/key.txt`, so a reinstall doesn't change `.sops.yaml` or the secrets
files. `just secrets-keygen <host>` makes it once and stores it on the control node in
`~/.config/nix-homelab/hosts/<host>.age`, outside the repo and encrypted for the admin key.
You edit with the admin age key in `~/.config/sops/age/keys.txt`, whose public half is the
first recipient in `.sops.yaml`. That file is encrypted with a password, which sops and the
secrets recipes ask for. Without it, nobody can edit the secrets or read the host
keys, so back it up. Every age key is post-quantum (`age1pq1...`): age refuses to mix them
with classic recipients.

**Login passwords.** `just set-password <host> <user>` asks twice, needs 15 characters with all
four character classes, and writes the hash to `secrets/<host>.yaml` as
`login-password-<user>`. Run it again to change a password, then deploy. A host fails to
evaluate while its file lacks one. The hashes are encrypted, but anyone with a copy of the
file and an age key can try to guess the password offline, so a long random password is the
defence. A fresh host has no age key, so no login password, until `just secrets-push` (see below).

**Service secrets.** `just secrets-init <host>` asks twice for the Technitium admin password,
for the Cloudflare API token below and for each login password, then creates
`secrets/<host>.yaml` encrypted for the admin key, and for the host's key too if
`just secrets-keygen <host>` already ran, and never replaces a file. Edit or read it with
`sops`. Technitium's password is set on its first start only, so
changing it needs the [rotation order](manual-setup.md#service-passwords). No decrypted file belongs in the repo,
and `.gitignore` blocks the usual names (`*.dec`, `*.decrypted`, `keys.txt`).

**Cloudflare API token.** The key is `cloudflare-dns-api-token`, the bare token on one line.
`just secrets-init` asks for it, and a file made before that needs it added with
`sops secrets/<host>.yaml` before deploying, or the deploy fails. It lets the host answer Let's Encrypt's DNS challenge for
`homelab.zezura.cc`, which is the only DNS record it ever creates. The token itself can edit
any DNS record in the zone. To narrow that, delegate `_acme-challenge` with a CNAME to a
separate zone and give the token that zone only. In the Cloudflare
dashboard, go to My Profile, API Tokens, Create Token, Create Custom Token, and give it:

- Permissions: Zone, Zone, Read and Zone, DNS, Edit. Edit alone isn't enough, because the
  client reads the zone's ID first.
- Zone Resources: Include, Specific zone, `zezura.cc`.

The same token can go in several hosts' files. To rotate it, roll the token in the dashboard,
change the value with sops and deploy.

**New host key.** `just secrets-keygen <host>` sets the recipient marked `# host` in
`.sops.yaml`, keeping every other recipient such as a second admin key, and re-encrypts
`secrets/<host>.yaml` if it exists. It refuses if the key file exists. Commit both files
once, before you build the host's ISO: `just iso` refuses a file that isn't encrypted for the
host's key.

**After a reinstall.** The new install has no key yet, so its Technitium container skips
its start until the secrets exist, which they do after you push the key and deploy. `just secrets-push <host>` pins the host's SSH key after you
check its fingerprint on the host's console (see
[SSH host keys](networking.md#ssh-host-keys)), decrypts the host's age key with the admin
key and sends it to the host's `install-age-key` command. `captain` may run only that
command without a sudo password, since a fresh host has none yet. It reads one age key from
stdin, refuses to replace an existing one, and activates the system again, which sets the
login passwords. To replace a host's key, remove `/var/lib/sops-nix/key.txt` there with
`sudo` first, or, if the host has no login password yet (a fresh install), reinstall it from
an ISO built after `just secrets-keygen`. The key only goes through pipes, and no repo file changes. Push refuses a key
that doesn't match the `# host` recipient. `just vm create` prints this step, and `just deploy` checks that
the secrets file is encrypted for the host and that the key is on the host, and refuses,
naming `secrets-keygen` or `secrets-push`, if not. The steps are in
[`manual-setup.md`](manual-setup.md#push-the-key-and-deploy).

Pushing the key doesn't change the values, and the old ciphertext stays in git history.
After a compromise, [rotate the key and change the values](manual-setup.md#after-a-compromise).

The steps for all of this are in
[`manual-setup.md`](manual-setup.md).
