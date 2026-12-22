#!/usr/bin/env bash
# Manages secrets/<host>.yaml, which a host decrypts with a fixed post-quantum age key that survives reinstalls.
# Environment: DEPLOY_USER (default captain), NIX_HOMELAB_HOST_KEYS, SOPS_AGE_KEY_FILE, NIX_SSHOPTS (set by just).
set -euo pipefail

cd "$(dirname "$0")/.."

user=${DEPLOY_USER:-captain}
prompted_names=(technitium-admin-password cloudflare-dns-api-token)
# The secrets nobody types in, which init and generate fill with random values.
random_names=(pocket-id-encryption-key pocket-id-api-key technitium-sso-client-secret grafana-sso-client-secret grafana-secret-key)
fetched=
host_keys=${NIX_HOMELAB_HOST_KEYS:-$HOME/.config/nix-homelab/hosts}
admin_identity=${SOPS_AGE_KEY_FILE:-$HOME/.config/sops/age/keys.txt}
remote_key=/var/lib/sops-nix/key.txt

usage() {
    cat << EOF
usage: $0 <command> <host> [...]
  init <host>                  create secrets/<host>.yaml from prompted and random secrets
  keygen <host>                create the host's age key and set it in .sops.yaml
  set-password <host> <user>   store a login password hash in secrets/<host>.yaml
  generate <host>              add a random value for each missing random secret
  push <host> <target>         pin the host's SSH key, then install its age key
  check <host> [<target>]      verify the secrets file, and the target's pin and key
EOF
}

usage_error() {
    usage >&2
    exit 2
}

die() {
    echo "$*" >&2
    exit 1
}

case "${1:-}" in
    -h | --help)
        usage
        exit 0
        ;;
esac
[ $# -ge 2 ] || usage_error
action=$1
host=$2
[[ $host =~ ^[a-z][a-z0-9-]*$ ]] || die "invalid host name: $host"
file=secrets/$host.yaml
key_file=$host_keys/$host.age
rule='.creation_rules[] | select(.path_regex == "^secrets/" + strenv(HOST) + "\\.yaml$") | .key_groups[0].age'

# The functions below return values in globals: login_users, answer, target, addr, known_hosts,
# pinned, host_recipient and fetched.
need() {
    command -v "$1" > /dev/null || die "$1 is missing: enter the dev shell with 'nix develop'"
}

read_login_users() {
    need nix
    local out
    out=$(nix eval --raw --file modules/nixos/login-users.nix --apply 'builtins.concatStringsSep "\n"') ||
        die "could not read modules/nixos/login-users.nix"
    mapfile -t login_users <<< "$out"
}

prompt_twice() {
    local second
    IFS= read -r -s -p "$1 for $host: " answer || die "no answer: nothing was changed"
    echo >&2
    IFS= read -r -s -p "Repeat it: " second || die "no answer: nothing was changed"
    echo >&2
    [ -n "$answer" ] || die "$1 is empty: nothing was changed"
    [ "$answer" = "$second" ] || die "the two entries differ: nothing was changed"
}

# Needs a strong password, since a leaked copy of the hash can be cracked offline.
prompt_login_hash() {
    need mkpasswd
    prompt_twice "login password of $1"
    if [ "${#answer}" -lt 15 ] || [[ ! $answer =~ [A-Z] ]] || [[ ! $answer =~ [a-z] ]] || [[ ! $answer =~ [0-9] ]] || [[ ! $answer =~ [^A-Za-z0-9] ]]; then
        die "Use at least 15 characters with upper and lower case, a digit and a symbol: a leaked copy of the encrypted hash can be cracked offline, so only the password protects it"
    fi
    answer=$(printf %s "$answer" | mkpasswd --method=yescrypt --stdin)
    [[ $answer == \$y\$* ]] || die "could not hash the password"
}

# Sets answer to 64 random hex characters.
random_answer() {
    need openssl
    answer=$(openssl rand -hex 32)
    [[ $answer =~ ^[0-9a-f]{64}$ ]] || die "could not generate a random value"
}

# Prints a YAML entry with a single-quoted string, where a ' is written as ''.
yaml_entry() {
    printf "%s: '%s'" "$1" "${2//"'"/"''"}"
}

parse_target() {
    target=$1
    [[ $target == *@* ]] || target=$user@$target
    [[ $target =~ ^[A-Za-z0-9._-]+@[A-Za-z0-9._:][A-Za-z0-9._:-]*$ ]] || die "invalid target: $target"
    addr=${target#*@}
}

find_known_hosts() {
    : "${NIX_SSHOPTS:?run this through just, which sets it}"
    # NIX_SSHOPTS is a word list, so it is left unquoted.
    # shellcheck disable=SC2086
    known_hosts=$(ssh -G $NIX_SSHOPTS -- "$target" | awk '$1 == "userknownhostsfile" { print $2; exit }')
    [ -n "$known_hosts" ] || die "could not find the known_hosts file for $target"
}

read_pin() {
    pinned=
    [ -f "$known_hosts" ] || return 0
    pinned=$(ssh-keygen -F "$addr" -f "$known_hosts" | awk '$1 !~ /^#/ && $2 == "ssh-mldsa44-ed25519" { print $2, $3; exit }' || true)
}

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
        pinned=$(ssh-keyscan -T 10 -t mldsa44-ed25519 -- "$addr" 2> /dev/null | awk '$2 == "ssh-mldsa44-ed25519" { print $2, $3; exit }')
        [[ $pinned =~ ^ssh-mldsa44-ed25519\ AAAA[A-Za-z0-9+/]+={0,2}$ ]] || die "could not fetch a valid SSH host key from $addr"
        echo "Fetched SSH host key of $addr:" >&2
        fetched=1
    fi
    printf '%s\n' "$pinned" | ssh-keygen -lf /dev/stdin >&2
    echo "Compare it with 'ssh-keygen -lf /etc/ssh/ssh_host_mldsa44_ed25519_key.pub' on the host's console." >&2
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
    # shellcheck disable=SC2086
    ssh $NIX_SSHOPTS -- "$target" true || die "could not connect to $target with the pinned host key"
}

case "$action" in
    init)
        [ $# -eq 2 ] || usage_error
        need sops
        need yq
        [ ! -e "$file" ] || die "$file exists: edit it with 'sops $file'"
        grep -q "path_regex: ^secrets/$host\\\\.yaml\\$" .sops.yaml || die "no rule for $file in .sops.yaml"
        read_login_users
        # The plaintext only exists in variables, and as a pipe into sops.
        yaml=
        for name in "${prompted_names[@]}"; do
            prompt_twice "$name"
            yaml+=$(yaml_entry "$name" "$answer")$'\n'
        done
        for name in "${random_names[@]}"; do
            random_answer
            yaml+=$(yaml_entry "$name" "$answer")$'\n'
        done
        for login in "${login_users[@]}"; do
            prompt_login_hash "$login"
            yaml+=$(yaml_entry "login-password-$login" "$answer")$'\n'
        done
        tmp=$(mktemp "secrets/.$host.XXXXXX")
        trap 'rm -f -- "$tmp"' EXIT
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
    set-password)
        [ $# -eq 3 ] || usage_error
        need sops
        login=$3
        read_login_users
        printf '%s\n' "${login_users[@]}" | grep -Fxq -- "$login" ||
            die "$login is not a login user: pick one of ${login_users[*]}"
        [ -f "$file" ] || die "no $file: run 'just secrets-init $host'"
        prompt_login_hash "$login"
        # The hash goes to sops through a pipe, so it never reaches the disk or a command line.
        sops set --value-file "$file" "[\"login-password-$login\"]" <(printf '"%s"' "$answer")
        echo "Set $login's password in $file. It takes effect at the next 'just secrets-push $host', or deploy for a host that has its key."
        ;;
    generate)
        [ $# -eq 2 ] || usage_error
        need sops
        [ -f "$file" ] || die "no $file: run 'just secrets-init $host'"
        # A key that exists is never replaced: some of them can't change on a running host.
        added=0
        for name in "${random_names[@]}"; do
            if grep -q "^$name:" "$file"; then
                echo "Kept $name: it is already set."
                continue
            fi
            random_answer
            # The value goes to sops through a pipe, so it never reaches the disk or a command line.
            sops set --value-file "$file" "[\"$name\"]" <(printf '"%s"' "$answer")
            echo "Added $name."
            added=$((added + 1))
        done
        [ "$added" -eq 0 ] || echo "Commit $file and deploy $host."
        ;;
    keygen)
        [ $# -eq 2 ] || usage_error
        need age
        need age-keygen
        need sops
        need yq
        [ ! -e "$key_file" ] || die "$key_file exists: delete it first only to rotate $host's key"
        export HOST=$host
        [ -n "$(yq "$rule" .sops.yaml)" ] || die "no rule for $file in .sops.yaml"
        # The plaintext key only exists in variables and pipes.
        secret=$(age-keygen -pq 2> /dev/null)
        key=$(printf '%s\n' "$secret" | age-keygen -y)
        [[ $key =~ ^age1pq1[a-z0-9]+$ ]] || die "could not generate an age key"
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
                [ -z "$created" ] || rm -f -- "$key_file"
            }
            rm -f -- "$backup" "$tmp"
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
        [ $# -eq 2 ] || [ $# -eq 3 ] || usage_error
        [ -f "$file" ] || die "no $file: run 'just secrets-init $host'"
        read_host_recipient
        [ -n "$host_recipient" ] || die "no key for $host in .sops.yaml: run 'just secrets-keygen $host'"
        grep -Fq "recipient: $host_recipient" "$file" ||
            die "$file isn't encrypted for $host's key ($host_recipient): run 'just secrets-keygen $host'"
        read_login_users
        for login in "${login_users[@]}"; do
            grep -q "^login-password-$login:" "$file" || die "$file has no login password for $login: run 'just set-password $host $login'"
        done
        [ $# -eq 3 ] || exit 0
        need ssh-keygen
        parse_target "$3"
        find_known_hosts
        read_pin
        [ -n "$pinned" ] || die "$addr's SSH host key isn't pinned: run 'just secrets-push $host' first"
        # shellcheck disable=SC2086
        ssh $NIX_SSHOPTS -- "$target" test -e "$remote_key" || die "$host has no key at $remote_key: run 'just secrets-push $host'"
        ;;
    push)
        [ $# -eq 3 ] || usage_error
        need age
        need age-keygen
        need yq
        [ -f "$key_file" ] || die "no $key_file: run 'just secrets-keygen $host'"
        read_host_recipient
        # The plaintext key only exists in variables and pipes. The key file also holds comment lines.
        secret=$(age -d -i "$admin_identity" "$key_file") || die "could not decrypt $key_file with $admin_identity"
        # Split so the pre-commit secrets check does not take it for a key.
        prefix='AGE-SECRET''-KEY-PQ-1'
        identity=$(printf '%s\n' "$secret" | grep -x "${prefix}[A-Z0-9]*") || die "$key_file holds no post-quantum age secret key"
        [ "$(printf '%s\n' "$identity" | age-keygen -y)" = "$host_recipient" ] ||
            die "$key_file doesn't match $host's recipient in .sops.yaml: run 'just secrets-keygen $host'"
        pin_and_connect "$3"
        # The host's install-age-key refuses to replace a key, and gets the key on stdin. A sudo rule
        # lets it run without a password, so a host with no passwords yet can be set up. The rule
        # names the store path, and sudo compares the resolved directory, so call it by that path.
        rc=0
        # shellcheck disable=SC2086
        printf '%s\n' "$identity" | ssh $NIX_SSHOPTS -- "$target" 'sudo -n "$(readlink -f /run/current-system/sw/bin/install-age-key)"' || rc=$?
        [ "$rc" -ne 3 ] || die "$host already has a key at $remote_key. If it has no login password yet (a fresh install), the way out is a reinstall from an ISO built after 'just secrets-keygen $host': 'just vm rebuild $host'. Otherwise remove the key with 'sudo rm $remote_key' on the host, then push again"
        [ "$rc" -eq 0 ] || die "could not install the key on $target"
        echo "Installed $host's key at $remote_key and set its login passwords. Deploy it with 'just deploy $host'."
        ;;
    *) usage_error ;;
esac
