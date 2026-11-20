# Secrets and passwords

Nothing secret is in the Nix store as plaintext, and no password is set by hand.

| What | Where | How it reaches the host |
| --- | --- | --- |
| `captain` and `riley` login passwords | `users/<name>.hash`, yescrypt, in git | `hashedPassword` in `modules/nixos/common.nix` |
| Technitium admin password | `secrets/<host>.yaml`, encrypted with sops | sops-nix decrypts it on the host, and a systemd credential carries it into its [container](containers.md#containers) |

**Keys.** Each host decrypts with an age key derived from its SSH host key
(`/etc/ssh/ssh_host_ed25519_key`), which never leaves it. You edit with the admin age key
in `~/.config/sops/age/keys.txt`, whose public half is the first recipient in
`.sops.yaml`. Without it, nobody can edit the secrets, so back it up. A fixed host key
committed to the repo would let anyone read the secrets, so the host keys are made on each
install instead.

**Login passwords.** `just set-password <user>` asks twice, needs 15 characters with all
four character classes, and writes the hash to `users/<name>.hash`. Run it again to change
a password, then deploy. The hashes are public, because this repo is, so anyone can try to
guess the password offline, and a long random password is the defence. They stay out of
sops so that a fresh install can log in before it has its host key rekeyed.

**Service passwords.** `just secrets-init <host>` asks twice for each password, then creates
`secrets/<host>.yaml` encrypted for the admin key only, and never replaces a file. Edit or read it with
`sops`. Technitium's password is set on its first start only, so changing it needs the
[rotation order](manual-setup.md#service-passwords). No decrypted file belongs in the repo,
and `.gitignore` blocks the usual names (`*.dec`, `*.decrypted`, `keys.txt`).

**After a reinstall.** A new install has a new host key, which can't decrypt anything yet,
so its Technitium container fails and restarts until you rekey.
`just secrets-rekey <host>` pins the host's SSH key after you check its fingerprint on the
host's console (see [SSH host keys](networking.md#ssh-host-keys)), then replaces the
recipient marked `# host` in `.sops.yaml`, keeping every other recipient such as a second
admin key, and re-encrypts `secrets/<host>.yaml`. `just vm create` prints this step, and
`just deploy` checks the host's key is a recipient first and refuses, naming this recipe,
if it isn't. Both need the dev shell, for `ssh-to-age`. The steps are in
[`manual-setup.md`](manual-setup.md#rekey-and-deploy).

Rekeying doesn't change the values, and the old ciphertext stays in git history. After a
compromise, [change them too](manual-setup.md#after-a-compromise).

The steps for all of this, and for moving an existing host here, are in
[`manual-setup.md`](manual-setup.md).
