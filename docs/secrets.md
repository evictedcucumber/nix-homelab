# Secrets and passwords

Nothing secret is in the Nix store as plaintext, and no password is set by hand. Recipe
behaviour is in `just --list`; the steps are in [manual-setup.md](manual-setup.md).

| What | Where | How it reaches the host |
| --- | --- | --- |
| `captain` and `riley` login passwords | `secrets/<host>.yaml`, yescrypt hashes encrypted with sops | sops-nix decrypts them before the users are set up, for `hashedPasswordFile` |
| Technitium admin password | `secrets/<host>.yaml`, encrypted with sops | sops-nix decrypts it on the host, and a systemd credential carries it into its [container](containers.md) |
| Cloudflare API token | `secrets/<host>.yaml`, encrypted with sops | sops-nix decrypts it on the host, and the [certificate](containers.md#certificate) issuing loads it |
| Pocket ID encryption key and API key, the single sign-on client secrets of Technitium and Grafana | `secrets/<host>.yaml`, encrypted with sops | sops-nix decrypts them on the host, and systemd credentials carry them into the [containers](containers.md#pocket-id) that need them |
| Grafana secret key | `secrets/<host>.yaml`, encrypted with sops | sops-nix decrypts it on the host, and a systemd credential carries it into the [container](containers.md#grafana) |

Each host decrypts with its own age key in `/var/lib/sops-nix/key.txt`, so a reinstall
doesn't change `.sops.yaml` or the secrets files. The control node keeps it in
`~/.config/nix-homelab/hosts/<host>.age`, outside the repo and encrypted for the admin key.
You edit with the admin age key in `~/.config/sops/age/keys.txt`, the first recipient in
`.sops.yaml`. Without it nobody can edit the secrets, so back it up. Every age key is
post-quantum (`age1pq1...`), and age refuses to mix them with classic recipients. The
login password hashes are encrypted, but anyone with a copy of the file and an age key can
try to guess them offline, so use long random passwords.

After a reinstall the new host has no age key, so its login passwords and its Technitium
container wait until [you push the key](manual-setup.md#push-the-key-and-deploy). After a
compromise, [rotate the key and the values](manual-setup.md#after-a-compromise).

## What to keep outside the repo

Every key in `secrets/<host>.yaml`, and whether you need its value anywhere but that file.
The keys that unlock the file itself are in [Back these up](manual-setup.md#back-these-up).

| Key | What it is | Keep a copy? | Changing it |
| --- | --- | --- | --- |
| `login-password-captain`, `login-password-riley` | Hashes of the login passwords | Yes: the passwords, in your password manager. The file only has the hashes | Any time: new hash, deploy |
| `technitium-admin-password` | Technitium's `lifepod` login | Yes, in your password manager: you sign in with it | Not through sops: Technitium reads it only on its first start, so change it in Technitium and then here |
| `cloudflare-dns-api-token` | Lets the host answer Let's Encrypt's DNS challenge | No, Cloudflare can roll a new one | Any time: roll it, change it, deploy |
| `pocket-id-encryption-key` | Encrypts Pocket ID's stored data | No, the file is enough | Never on a running Pocket ID: its stored data becomes unreadable |
| `pocket-id-api-key` | Lets the host set up Pocket ID's users and clients | No | Any time: change it, deploy |
| `technitium-sso-client-secret`, `grafana-sso-client-secret` | Each app's proof to Pocket ID that it's the registered client | No, both sides get it from this file | Any time: change it, deploy |
| `grafana-secret-key` | Encrypts the secrets Grafana stores | No, the file is enough | Never: Grafana can't decrypt what it stored with the old one |

You don't need to remember any of the "No" values, only to keep the file and the admin age
key: losing the age key is what loses them. A reinstall wipes the hosts' data, so a "Never"
key can take a new value then.

## Pocket ID

The keys are `pocket-id-encryption-key`, `pocket-id-api-key`, `technitium-sso-client-secret` and
`grafana-sso-client-secret`: each a random string of at least 16 printable characters on one
line, such as 32 from your password manager. A host that already has a `secrets/<host>.yaml`
needs them added with `sops secrets/<host>.yaml` before the deploy, or the build fails. Changing
the encryption key of a running Pocket ID breaks its stored data, so set it once.

## Grafana

The key `grafana-secret-key` is a random string on one line, such as 32 or more printable
characters from your password manager. It encrypts the secrets Grafana stores, and Grafana has no way to rotate it, so set it
once. `grafana-sso-client-secret` is under [Pocket ID](#pocket-id). A host that already has a
`secrets/<host>.yaml` needs both added with `sops secrets/<host>.yaml` before the deploy.

## Cloudflare API token

The key is `cloudflare-dns-api-token`, the bare token on one line. It lets the host answer
Let's Encrypt's DNS challenge for `homelab.zezura.cc`, which is the only DNS record it ever
creates, but the token itself can edit any DNS record in the zone. To narrow that,
delegate `_acme-challenge` with a CNAME to a separate zone and give the token that zone
only. In the Cloudflare dashboard, go to My Profile, API Tokens, Create Token, Create Custom
Token, and give it:

- Permissions: Zone, Zone, Read and Zone, DNS, Edit. Edit alone isn't enough, because the
  client reads the zone's ID first.
- Zone Resources: Include, Specific zone, `zezura.cc`.

The same token can go in several hosts' files. To rotate it, roll the token in the
dashboard, change the value with `sops secrets/<host>.yaml` and deploy.
