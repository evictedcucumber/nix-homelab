# Testing changes

`just test` runs what the changes since `main` can affect, without KVM or a deployed host.
Set `TEST_BASE` to compare with another branch.

| Step                                       | Without KVM         | Runs when                  |
| ------------------------------------------ | ------------------- | -------------------------- |
| `checks.x86_64-linux.eval`                 | Seconds             | A Nix file changed         |
| Build `dcyclops`, `tcyclops`               | Only what changed   | A Nix file changed         |
| `container-isolation`, `pihole`            | Under a minute each | A Nix file changed         |
| `nix-signing`, in QEMU                     | About a minute      | A Nix file changed         |
| `boot`, in QEMU                            | About a minute      | Its inputs changed, below  |

Nix caches results, so a step the change can't affect takes no time. `boot` runs when
`tests/boot.nix` or `dcyclops`'s kernel, initrd, stage 2, kernel modules or parameters,
sysctls or file systems change.

`eval` (in `tests/eval/`) breaks one thing at a time in `dcyclops` and checks that the
matching assertion fails, and that no real host fails any. It needs no VM or KVM, so
`just check` runs it too.

Name tests to run only those, whether anything changed or not:

```bash
just test boot pihole
```

`boot` only boots `dcyclops`, and QEMU skips its bootloader, so a change to only another
host's boot, or to GRUB, isn't covered. The nspawn tests can't check a container's
`privateUsers`, which they turn off to nest containers, so that's left to building the
hosts. Pi-hole's lookups and blocklist need an upstream, which the sandbox doesn't have.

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
which has no password. It's at `172.16.1.254`, and uses Pi-hole on `172.16.1.3` for DNS, so
name lookups fail unless `dcyclops` is running. It has no SSH and isn't managed by
`just deploy`.

Add a tool for the current shell with `nix shell nixpkgs#<package>`. Packages download
through Pi-hole's DNS, and go when the VM does.

To stress test DNS with the sample queries, which are in root's home directory:

```bash
nix shell nixpkgs#dnsperf -c dnsperf -d ~/tests/dns/queries.txt -s 172.16.1.3 -l 30 -c 10
```

To turn it off and delete it, with its folder under `E:\Hyper-V VMs` and its ISO:

```bash
just vm destroy dev
```
