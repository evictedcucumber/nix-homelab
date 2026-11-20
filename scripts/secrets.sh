#!/usr/bin/env bash
# secrets.sh init <host>
# secrets.sh check <host> <target>
# secrets.sh rekey <host> <target>
# Manages secrets/<host>.yaml. A host decrypts it with an age key derived from its SSH host
# key. rekey pins that key in known_hosts after the user compares its fingerprint with the
# host's console, and check and rekey derive the age recipient from the pinned key.
set -euo pipefail

cd "$(dirname "$0")/.."

user=${DEPLOY_USER:-captain}
names=(technitium-admin-password)
fetched=

usage() {
    echo "usage: $0 init <host> | $0 <check|rekey> <host> <target>" >&2
    exit 2
}

die() {
    echo "$*" >&2
    exit 1
}

[ $# -ge 2 ] || usage
action=$1
host=$2
[[ $host =~ ^[a-z][a-z0-9-]*$ ]] || die "invalid host name: $host"
file=secrets/$host.yaml

need() {
    command -v "$1" > /dev/null || die "$1 is missing: enter the dev shell with 'nix develop'"
}

# Sets target and addr from a host or user@host argument.
parse_target() {
    target=$1
    [[ $target == *@* ]] || target=$user@$target
    [[ $target =~ ^[A-Za-z0-9._-]+@[A-Za-z0-9._:-]+$ ]] || die "invalid target: $target"
    addr=${target#*@}
}

# Sets known_hosts to the file that pins the target's host key, as the SSH options say.
find_known_hosts() {
    : "${NIX_SSHOPTS:?run this through just, which sets it}"
    # NIX_SSHOPTS is a word list, so it is left unquoted.
    # shellcheck disable=SC2086
    known_hosts=$(ssh -G $NIX_SSHOPTS -- "$target" | awk '$1 == "userknownhostsfile" { print $2; exit }')
    [ -n "$known_hosts" ] || die "could not find the known_hosts file for $target"
}

# Sets pinned to the pinned "<type> <key>" of addr, or empty if there is none.
read_pin() {
    pinned=
    [ -f "$known_hosts" ] || return 0
    pinned=$(ssh-keygen -F "$addr" -f "$known_hosts" | awk '$1 !~ /^#/ && $2 == "ssh-ed25519" { print $2, $3; exit }')
}

# Sets key to the age recipient of the pinned host key.
pinned_recipient() {
    need ssh-to-age
    key=$(printf '%s\n' "$pinned" | ssh-to-age) || die "could not convert the pinned SSH host key of $addr"
    [[ $key =~ ^age1[a-z0-9]{58}$ ]] || die "unexpected age recipient for $addr"
}

case "$action" in
    init)
        [ $# -eq 2 ] || usage
        need sops
        [ ! -e "$file" ] || die "$file exists: edit it with 'sops $file'"
        grep -q "path_regex: ^secrets/$host\\\\.yaml\\$" .sops.yaml || die "no rule for $file in .sops.yaml"
        # The plaintext only exists in variables, and as a pipe into sops.
        yaml=
        for name in "${names[@]}"; do
            IFS= read -r -s -p "$name for $host: " first || die "no answer: nothing was created"
            echo >&2
            IFS= read -r -s -p "Repeat it: " second || die "no answer: nothing was created"
            echo >&2
            [ -n "$first" ] || die "$name is empty: nothing was created"
            [ "$first" = "$second" ] || die "the two $name entries differ: nothing was created"
            # A single-quoted YAML string, where a ' is written as ''.
            yaml+="$name: '${first//"'"/"''"}'"$'\n'
        done
        tmp=$(mktemp "secrets/.$host.XXXXXX")
        trap 'rm -f "$tmp"' EXIT
        printf %s "$yaml" | sops encrypt --filename-override "$file" --input-type yaml --output-type yaml /dev/stdin > "$tmp"
        mv -n "$tmp" "$file"
        [ ! -e "$tmp" ] || die "$file appeared meanwhile, so it was left alone"
        echo "Created $file for the admin key only. Once $host is installed, run 'just secrets-rekey $host'."
        ;;
    check)
        [ $# -eq 3 ] || usage
        [ -f "$file" ] || die "no $file: run 'just secrets-init $host'"
        need ssh-keygen
        parse_target "$3"
        find_known_hosts
        read_pin
        [ -n "$pinned" ] || die "$addr's SSH host key isn't pinned: run 'just secrets-rekey $host' first"
        pinned_recipient
        grep -Fq "recipient: $key" "$file" ||
            die "$file isn't encrypted for $host's current SSH host key ($key): run 'just secrets-rekey $host'"
        ;;
    rekey)
        [ $# -eq 3 ] || usage
        [ -f "$file" ] || die "no $file: run 'just secrets-init $host'"
        need sops
        need yq
        need ssh-keygen
        parse_target "$3"
        find_known_hosts
        read_pin
        if [ -n "$pinned" ]; then
            echo "SSH host key pinned for $addr:" >&2
        else
            # Only the type and key are kept, so nothing the host sends can reach the terminal.
            pinned=$(ssh-keyscan -T 10 -t ed25519 "$addr" 2> /dev/null | awk '$2 == "ssh-ed25519" { print $2, $3; exit }')
            [[ $pinned =~ ^ssh-ed25519\ AAAA[A-Za-z0-9+/]+={0,2}$ ]] || die "could not fetch a valid SSH host key from $addr"
            echo "Fetched SSH host key of $addr:" >&2
            fetched=1
        fi
        printf '%s\n' "$pinned" | ssh-keygen -lf /dev/stdin >&2
        echo "Compare it with 'ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub' on the host's console." >&2
        read -r -p "Does it match? [y/N] " answer || die "no answer: nothing was changed"
        [[ ${answer,,} == y || ${answer,,} == yes ]] || die "not confirmed: nothing was changed"
        if [ -n "$fetched" ]; then
            install -d -m 700 "$(dirname "$known_hosts")"
            tmp=$(mktemp "$known_hosts.XXXXXX")
            {
                [ ! -f "$known_hosts" ] || cat "$known_hosts"
                echo "$addr $pinned"
            } > "$tmp"
            mv "$tmp" "$known_hosts"
        fi
        # Proves the host holds the pinned key.
        # shellcheck disable=SC2086
        ssh $NIX_SSHOPTS -- "$target" true || die "could not connect to $target with the pinned host key"
        pinned_recipient
        backup=$(mktemp)
        succeeded=
        restore() {
            [ -n "$succeeded" ] || cp "$backup" .sops.yaml
            rm -f "$backup"
        }
        cp .sops.yaml "$backup"
        trap restore EXIT
        trap 'exit 130' INT TERM HUP
        # The recipient commented "host" is replaced in place, or added last if there is none.
        # shellcheck disable=SC2016
        HOST=$host KEY=$key yq -i '
            (.creation_rules[] | select(.path_regex == "^secrets/" + strenv(HOST) + "\\.yaml$") | .key_groups[0].age) |= (
                (strenv(KEY) | . line_comment = "host") as $new |
                (map(select(line_comment == "host")) | length) as $n |
                if $n > 0 then map(select(line_comment == "host") = $new) else . + [$new] end)' .sops.yaml
        grep -Fq "$key" .sops.yaml || die "could not rekey $file: .sops.yaml is unchanged"
        sops updatekeys -y "$file" || die "could not rekey $file: .sops.yaml is unchanged"
        succeeded=1
        echo "Encrypted $file for $host's key $key. Deploy it with 'just deploy $host'."
        ;;
    *) usage ;;
esac
