# Checks

`just check` runs `nix flake check`: it checks formatting and evaluates every host and
output. A host fails to evaluate while its secrets file lacks the login passwords.

## Pre-commit checks

The dev shell installs a Git pre-commit hook (`lefthook.yml`) that rejects the commit if
either check fails. `just pre-commit` runs it on every file.

- `nix fmt -- --ci` checks the staged files with the same formatters and linters as
  `just fmt`. If a formatter rewrites a file, `git add` it and commit again.
- `scripts/check-secrets.sh` checks that every `secrets/*.yaml` is fully sops-encrypted and
  that no private key is staged.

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
