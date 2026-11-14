# Packages

`modules/nixos/minimal.nix` keeps hosts to a server's package set, using the nixpkgs
minimal profile. Hosts have no man pages or other docs, `git`, `vim`, `htop`, `rsync`,
`strace`, or copy of nixpkgs, and `nano` is the only editor. Of the NixOS tools, only
`nixos-generate-config` stays, for `just hardware-config`. Add a package a host really
needs to `environment.systemPackages`, then deploy it. There's no `nixos-rebuild` on the
hosts, so to go back, boot an earlier generation or deploy an earlier commit.

## Packages from stable

Everything comes from `nixos-unstable`. When a package is broken there, take that
one package from `nixos-26.05` instead:

```nix
environment.systemPackages = [ pkgs.stable.somePackage ];
```

Stable is only evaluated when something uses it. It stays on 26.05 because
`nixos-26.11` has no branch yet. When a new NixOS release comes out, update the
`nixpkgs-stable` URL in `flake.nix`.
