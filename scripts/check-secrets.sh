#!/usr/bin/env bash
# check-secrets.sh <path>...
# Pre-commit check on the staged content (not the working tree) of the given paths: a
# secrets file must be sops-encrypted, and no private key may be committed but the tests' age key.
set -uo pipefail

age_key='AGE-SECRET''-KEY-'
# PEM or OpenSSH private keys, and Nix signing secrets (a name, then 64 bytes in base64).
other_keys='-----BEGIN [A-Z ]*PRIVATE KEY-----|^[A-Za-z0-9._-]+:[A-Za-z0-9+/]{86}==$'
allowed=tests/secrets/age-key.txt
status=0

fail() {
    echo "$1" >&2
    status=1
}

for path in "$@"; do
    content=$(git show ":$path" 2> /dev/null) || continue

    if [[ $path =~ (^|/)secrets/[^/]+\.yaml$ ]]; then
        if ! grep -q '^sops:' <<< "$content"; then
            fail "$path has no top-level 'sops:' key, so it isn't sops-encrypted"
        elif ! awk '
            /^sops:/ { in_sops = 1; next }
            /^[^[:space:]#]/ { in_sops = 0 }
            in_sops || /^[[:space:]]*(#|$)/ { next }
            { v = $0; sub(/^[[:space:]]*(-[[:space:]]+)?/, "", v) }
            v ~ /^[^:[:space:]]+:[[:space:]]*$/ { next }
            v !~ /^["\047]?ENC\[/ { sub(/^[^:]*:[[:space:]]*/, "", v) }
            v !~ /^["\047]?ENC\[/ { bad = 1 }
            END { exit bad }' <<< "$content"; then
            fail "$path has a value that isn't ENC[...]: it isn't fully sops-encrypted"
        fi
    fi

    if [ "$path" != "$allowed" ] && grep -aq -- "$age_key" <<< "$content"; then
        fail "$path contains an age private key"
    fi
    if grep -aqE -- "$other_keys" <<< "$content"; then
        fail "$path contains an SSH, PEM or Nix signing private key"
    fi
done

exit "$status"
