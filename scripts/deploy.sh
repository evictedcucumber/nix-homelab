#!/usr/bin/env bash
# Builds a host here, signs and copies the closure, then activates it with one sudo prompt.
# Environment: DEPLOY_USER (default captain), NIX_HOMELAB_SIGNING_KEY, NIX_SSHOPTS (set by just).
set -euo pipefail

cd "$(dirname "$0")/.."

user=${DEPLOY_USER:-captain}
key=${NIX_HOMELAB_SIGNING_KEY:-$HOME/.config/nix-homelab/signing.key}

default_address() {
    local address
    # shellcheck disable=SC2016
    address=$(nix eval --raw ".#nixosConfigurations.$1.config" \
        --apply 'c: if c.lan.prefix == null || !c.services.openssh.enable then "" else "${c.lan.prefix}.${toString c.lan.hostNumber}"') &&
        [ -n "$address" ] || {
        echo "no address for $1: it needs a nixosConfigurations entry that sets lan.prefix and runs SSH" >&2
        return 1
    }
    echo "$address"
}

usage() {
    echo "usage: $0 address <host> | $0 <switch|test> <host>" >&2
    exit 2
}

[ $# -eq 2 ] || usage
action=$1
host=$2
[[ $host =~ ^[a-z][a-z0-9-]*$ ]] || {
    echo "invalid host name: $host" >&2
    exit 2
}

[[ $user =~ ^[a-z_][a-z0-9_-]*$ ]] || {
    echo "invalid deploy user: $user" >&2
    exit 2
}

if [ "$action" = address ]; then
    default_address "$host"
    exit
fi

case "$action" in
    switch | test) ;;
    *) usage ;;
esac

: "${NIX_SSHOPTS:?run this through just, which sets it}"

target=$user@$(default_address "$host")

[ -s "$key" ] || {
    echo "no signing key at $key: run 'just signing-key'" >&2
    exit 1
}

# NIX_SSHOPTS is a word list, so it is left unquoted.
# shellcheck disable=SC2086,SC2029
ssh $NIX_SSHOPTS -- "$target" true || {
    echo "cannot connect to $target: if its host key is unknown or changed, run 'just secrets-push $host' first" >&2
    exit 1
}

# The host can only decrypt its secrets if they're encrypted for its age key and it has the key.
scripts/secrets.sh check "$host" "$target"

out=$(nix build --no-link --print-out-paths ".#nixosConfigurations.$host.config.system.build.toplevel")
nix store sign --recursive --key-file "$key" "$out"
nix copy --to "ssh-ng://$target" "$out"

# shellcheck disable=SC2086,SC2029
ssh $NIX_SSHOPTS -- "$target" nix store diff-closures /run/current-system "$out" || true

read -r -p "Activate this on $host? [y/N] " answer || answer=n
case "$answer" in
    [yY] | [yY][eE][sS]) ;;
    *)
        echo "Not activated." >&2
        exit 1
        ;;
esac

exec nixos-rebuild "$action" --store-path "$out" --target-host "$target" \
    --elevate sudo --ask-elevate-password
