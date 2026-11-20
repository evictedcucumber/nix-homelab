# Testing changes

`just test` runs what the changes since `main` can affect, without KVM or a deployed host.
Set `TEST_BASE` to compare with another branch. Any change counts except to `*.md`,
`scripts/`, the `justfile`, `LICENSE`, `.gitignore`, `.envrc` and `lefthook.yml`.

| Step                                       | Without KVM         | Runs when                  |
| ------------------------------------------ | ------------------- | -------------------------- |
| `checks.x86_64-linux.eval`                 | Seconds             | A change counts            |
| Build `dcyclops`, `tcyclops`               | Only what changed   | A change counts            |
| Evaluate the install ISOs                  | Seconds             | A change counts            |
| `container-isolation`, `lan`, `technitium` | Under a minute each | A change counts            |
| `nix-signing`, `ssh-limit`, in QEMU        | About a minute each | A change counts            |
| `boot-<host>`, in QEMU                     | About a minute      | Its inputs changed, below  |

Nix caches results, so a step the change can't affect takes no time. `boot-<host>` boots
`dcyclops` or `tcyclops`, and runs when `tests/boot.nix` or that host's kernel, initrd, stage 2, kernel modules or parameters,
sysctls or file systems change.

`eval` (in `tests/eval/`) breaks one thing at a time in `dcyclops` and checks that the
matching assertion fails, that no real host fails any, and that `dcyclops` and `tcyclops`
keep their Nix trust, SSH and firewall settings. It needs no VM or KVM, so
`just check` runs it too.

Name tests to run only those, whether anything changed or not:

```bash
just test boot-dcyclops technitium
```

QEMU skips the bootloader, so a change to systemd-boot isn't covered. The nspawn tests can't check a container's
`privateUsers`, which they turn off to nest containers, so that's left to building the
hosts. Technitium's lookups need an upstream, which the sandbox doesn't have.

The tests decrypt `tests/secrets/secrets.yaml` with the throwaway key beside it, and use
throwaway login hashes. Their values are public on purpose and protect nothing, so never
reuse them. The real `users/*.hash` files don't matter to the tests or `just check`, which
pass without them.

The nspawn tests need Nix settings on the machine that builds, which is the control node, listed in
[`manual-setup.md`](manual-setup.md#nix-settings-for-the-tests), set in the control node's NixOS configuration.

## Testing from a desktop

`dev` is a temporary XFCE desktop with Firefox and a terminal, for testing services on
`dcyclops` from another machine on its network:

```bash
just vm create dev
```

Open `[nix] dev` in Hyper-V Manager. It installs itself, reboots, and logs in as `root`,
which has no password. It's at `172.16.1.254`, and uses Technitium on `172.16.1.3` for DNS, so
name lookups fail unless `dcyclops` is running. It has no SSH and isn't managed by
`just deploy`.

Add a tool for the current shell with `nix shell nixpkgs#<package>`. Packages download
through Technitium's DNS, and go when the VM does.

To stress test DNS with the sample queries, which are in root's home directory:

```bash
nix shell nixpkgs#dnsperf -c dnsperf -d ~/tests/dns/queries.txt -s 172.16.1.3 -l 30 -c 10
```

To turn it off and delete it, with its folder under `E:\Hyper-V VMs` and its ISO:

```bash
just vm destroy dev
```

## Pre-commit checks

The dev shell installs a Git pre-commit hook (`lefthook.yml`) that rejects the commit if
either check fails. `just pre-commit` runs it on every file.

- `nix fmt -- --ci` checks the staged files with the same formatters and linters as
  `just fmt`. If a formatter rewrites a file, `git add` it and commit again.
- `scripts/check-secrets.sh` checks that every `secrets/*.yaml` is fully sops-encrypted and
  that no private key is staged, other than the tests' throwaway age key.

## Vulnerability scan

`just vulnix <host>` builds the host's system closure on the control node and scans it with
[vulnix](https://github.com/nix-community/vulnix), which downloads the NVD feed, so it
never runs on a host. vulnix exits 2 when it reports vulnerabilities, and the recipe then
prints a note.

To accept a finding, add it to `vulnix-whitelist.toml`, with a reason:

```toml
["openssl-3.0.0"]
cve = ["CVE-2024-0000"]
comment = "not reachable from the network"
```

`vulnix --write-whitelist FILE` can generate entries from the current findings.
