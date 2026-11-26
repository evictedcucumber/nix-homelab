#!/usr/bin/env bash
# secrets.sh init <host>
# secrets.sh keygen <host>
# secrets.sh check <host> <target>
# secrets.sh push <host> <target>
# Manages secrets/<host>.yaml. A host decrypts it with a fixed age key that survives
# reinstalls. keygen creates it once, encrypted for the admin key, outside the repo, and sets
# it as the host's recipient in .sops.yaml. push pins the host's SSH host key in known_hosts
# after the user compares its fingerprint with the host's console, then installs the key.
set -euo pipefail

cd "$(dirname "$0")/.."

user=${DEPLOY_USER:-captain}
names=(technitium-admin-password nginx-proxy-manager-admin-password cloudflare-dns-api-token)
fetched=
host_keys=${NIX_HOMELAB_HOST_KEYS:-$HOME/.config/nix-homelab/hosts}
admin_identity=${SOPS_AGE_KEY_FILE:-$HOME/.config/sops/age/keys.txt}
remote_key=/var/lib/sops-nix/key.txt

usage() {
    echo "usage: $0 <init|keygen> <host> | $0 <check|push> <host> <target>" >&2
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
key_file=$host_keys/$host.age
rule='.creation_rules[] | select(.path_regex == "^secrets/" + strenv(HOST) + "\\.yaml$") | .key_groups[0].age'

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

# Sets host_recipient to the recipient commented "host" in .sops.yaml, or empty if there is none.
read_host_recipient() {
    need yq
    # shellcheck disable=SC2016
    host_recipient=$(HOST=$host yq "$rule"' | .[] | select(line_comment == "host")' .sops.yaml)
}

# Pins the host's SSH host key, after the user compares its fingerprint, and proves the connection.
pin_and_connect() {
    need ssh-keygen
    parse_target "$1"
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
}

case "$action" in
    init)
        [ $# -eq 2 ] || usage
        need sops
        need yq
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
        read_host_recipient
        if [ -n "$host_recipient" ]; then
            echo "Created $file for the admin key and $host's key."
        else
            echo "Created $file for the admin key only. Run 'just secrets-keygen $host' to add $host's key."
        fi
        ;;
    keygen)
        [ $# -eq 2 ] || usage
        need age
        need age-keygen
        need sops
        need yq
        [ ! -e "$key_file" ] || die "$key_file exists: delete it first only to rotate $host's key"
        export HOST=$host
        [ -n "$(yq "$rule" .sops.yaml)" ] || die "no rule for $file in .sops.yaml"
        # The plaintext key only exists in variables and pipes.
        secret=$(age-keygen 2> /dev/null)
        key=$(printf '%s\n' "$secret" | age-keygen -y)
        [[ $key =~ ^age1[a-z0-9]{58}$ ]] || die "could not generate an age key"
        mapfile -t admins < <(yq "$rule"' | .[] | select(line_comment != "host")' .sops.yaml)
        [ ${#admins[@]} -gt 0 ] || die "no admin recipient for $file in .sops.yaml"
        recipients=()
        for admin in "${admins[@]}"; do recipients+=(-r "$admin"); done
        install -d -m 700 "$host_keys"
        tmp=$(mktemp "$key_file.XXXXXX")
        backup=$(mktemp)
        succeeded=
        created=
        restore() {
            [ -n "$succeeded" ] || {
                cp "$backup" .sops.yaml
                [ -z "$created" ] || rm -f "$key_file"
            }
            rm -f "$backup" "$tmp"
        }
        cp .sops.yaml "$backup"
        trap restore EXIT
        trap 'exit 130' INT TERM HUP
        printf '%s\n' "$secret" | age -e -a "${recipients[@]}" > "$tmp"
        mv -n "$tmp" "$key_file"
        [ ! -e "$tmp" ] || die "$key_file appeared meanwhile, so it was left alone"
        created=1
        # The recipient commented "host" is replaced in place, or added last if there is none.
        # shellcheck disable=SC2016
        KEY=$key yq -i "($rule)"' |= (
            (strenv(KEY) | . line_comment = "host") as $new |
            (map(select(line_comment == "host")) | length) as $n |
            if $n > 0 then map(select(line_comment == "host") = $new) else . + [$new] end)' .sops.yaml
        grep -Fq "$key" .sops.yaml || die "could not set $host's recipient: .sops.yaml is unchanged"
        if [ -f "$file" ]; then
            sops updatekeys -y "$file" || die "could not rekey $file: .sops.yaml is unchanged"
        fi
        succeeded=1
        echo "Created $key_file with the recipient $key."
        echo "Commit .sops.yaml and $file, then run 'just secrets-push $host'."
        ;;
    check)
        [ $# -eq 3 ] || usage
        [ -f "$file" ] || die "no $file: run 'just secrets-init $host'"
        read_host_recipient
        [ -n "$host_recipient" ] || die "no key for $host in .sops.yaml: run 'just secrets-keygen $host'"
        grep -Fq "recipient: $host_recipient" "$file" ||
            die "$file isn't encrypted for $host's key ($host_recipient): run 'just secrets-keygen $host'"
        need ssh-keygen
        parse_target "$3"
        find_known_hosts
        read_pin
        [ -n "$pinned" ] || die "$addr's SSH host key isn't pinned: run 'just secrets-push $host' first"
        # shellcheck disable=SC2086
        ssh $NIX_SSHOPTS -- "$target" test -e "$remote_key" || die "$host has no key at $remote_key: run 'just secrets-push $host'"
        ;;
    push)
        [ $# -eq 3 ] || usage
        need age
        need age-keygen
        need yq
        [ -f "$key_file" ] || die "no $key_file: run 'just secrets-keygen $host'"
        read_host_recipient
        # The plaintext key only exists in variables and pipes.
        secret=$(age -d -i "$admin_identity" "$key_file") || die "could not decrypt $key_file with $admin_identity"
        [ "$(printf '%s\n' "$secret" | age-keygen -y)" = "$host_recipient" ] ||
            die "$key_file doesn't match $host's recipient in .sops.yaml: run 'just secrets-keygen $host'"
        pin_and_connect "$3"
        # The key is written to the host's tmpfs first, then installed by root.
        # shellcheck disable=SC2086
        remote_tmp=$(printf '%s\n' "$secret" | ssh $NIX_SSHOPTS -- "$target" \
            '[ -n "$XDG_RUNTIME_DIR" ] && umask 077 && f=$(mktemp "$XDG_RUNTIME_DIR/sops-key.XXXXXX") && cat > "$f" && echo "$f"') ||
            die "could not copy the key to $target"
        # shellcheck disable=SC2086
        remove_remote_tmp() { ssh $NIX_SSHOPTS -- "$target" rm -f "'$remote_tmp'" || true; }
        [[ $remote_tmp =~ ^/run/user/[0-9]+/sops-key\.[A-Za-z0-9]+$ ]] || die "unexpected temporary file on $target: $remote_tmp"
        trap remove_remote_tmp EXIT
        # shellcheck disable=SC2086
        ssh -t $NIX_SSHOPTS -- "$target" "sudo install -d -m 755 /var/lib/sops-nix && sudo install -m 600 -o root -g root '$remote_tmp' $remote_key" ||
            die "could not install the key on $target"
        echo "Installed $host's key at $remote_key. Deploy it with 'just deploy $host'."
        ;;
    *) usage ;;
esac
