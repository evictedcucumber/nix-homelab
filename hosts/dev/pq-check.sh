#!/usr/bin/env bash
# Checks from the LAN that dcyclops's post-quantum channels negotiate PQ and refuse classical key
# exchange, and reports what is still classical. Needs openssh, openssl, gnutls and curl, and the
# PQ_* variables that hosts/dev/configuration.nix sets.
set -euo pipefail

usage() {
    cat << 'EOF'
Usage: pq-check [-h]

Checks from the LAN that dcyclops's post-quantum (PQ) channels negotiate PQ key exchange and
refuse classical, and reports what is still classical. Each line starts with:
  PASS       PQ in use as configured
  FAIL       should be PQ and isn't
  CLASSICAL  still classical, waiting on something outside this repo
  WAIT       a remote server or tool doesn't support it yet
  READY      the blocker is gone, so it can be migrated now
Exits 1 if any line is FAIL.
EOF
}

case ${1:-} in
    -h | --help)
        usage
        exit 0
        ;;
    '') ;;
    *)
        usage >&2
        exit 2
        ;;
esac

: "${PQ_HOST:?}" "${PQ_PROXY:?}" "${PQ_DNS:?}" "${PQ_DOMAIN:?}" "${PQ_ACME_HOST:?}"
: "${PQ_NIX_KEYS:?}" "${PQ_SOPS_CONFIG:?}" "${PQ_CA_FILE=}"

classical_tls_groups=X25519:P-256:P-384:P-521
failed=0

report() {
    printf '%-9s %s\n' "$1" "$2"
    if [[ $1 == FAIL ]]; then failed=1; fi
}

section() { printf '\n== %s\n' "$1"; }

# Prints the handshake summary, or the error, of a TLS 1.3 connection offering only $3.
tls() {
    timeout 10 openssl s_client -connect "$1" -servername "$2" -groups "$3" -tls1_3 -brief \
        < /dev/null 2>&1 || true
}

negotiated_group() { sed -n 's/^Negotiated TLS1.3 group: //p' <<< "$1"; }

# Passes when the server negotiates $4 and refuses a client offering only classical groups.
pq_only() {
    local name=$1 addr=$2 sni=$3 group=$4 out
    out=$(tls "$addr" "$sni" "$group")
    if [[ $(negotiated_group "$out") != "$group" ]]; then
        report FAIL "$name: no $group handshake with $addr"
    elif grep -q '^CONNECTION ESTABLISHED' <<< "$(tls "$addr" "$sni" "$classical_tls_groups")"; then
        report FAIL "$name: $addr also accepts classical groups"
    else
        report PASS "$name: $group, classical refused"
    fi
}

# Whether a server accepts a client offering only $3, for remote ends dcyclops connects to.
accepts() { [[ $(negotiated_group "$(tls "$1" "$2" "$3")") == "$3" ]]; }

# The signature the server's certificate key made in the handshake, such as ecdsa_secp384r1_sha384.
signature_type() {
    sed -n 's/^Signature type: //p' <<< "$(tls "$1" "$2" X25519MLKEM768)"
}

ssh_probe() {
    # Only watches the key exchange: no credentials are offered, so the host key needn't be known.
    timeout 20 ssh -vv -F none -o BatchMode=yes -o ConnectTimeout=10 \
        -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
        -o PubkeyAuthentication=no -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no \
        "$@" "probe@$PQ_HOST" true 2>&1 || true
}

ssh_expect() {
    local name=$1 pattern=$2
    shift 2
    if grep -qF -- "$pattern" <<< "$(ssh_probe "$@")"; then
        report PASS "$name"
    else
        report FAIL "$name"
    fi
}

check_ssh() {
    section "SSH to dcyclops ($PQ_HOST:22)"
    local kex
    for kex in mlkem768x25519-sha256 sntrup761x25519-sha512; do
        ssh_expect "key exchange $kex" "kex: algorithm: $kex" -o KexAlgorithms="$kex"
    done
    ssh_expect "host key ssh-mldsa44-ed25519" "kex: host key algorithm: ssh-mldsa44-ed25519" \
        -o HostKeyAlgorithms=ssh-mldsa44-ed25519
    ssh_expect "classical key exchange refused" "no matching key exchange method found" \
        -o KexAlgorithms=curve25519-sha256,ecdh-sha2-nistp384,diffie-hellman-group16-sha512
    ssh_expect "classical host keys refused" "no matching host key type found" \
        -o HostKeyAlgorithms=ssh-ed25519,ecdsa-sha2-nistp384,rsa-sha2-512
}

check_lan_tls() {
    section "TLS served on the LAN"
    local console="technitium.$PQ_DOMAIN" dns="dns.$PQ_DOMAIN" group code
    local curl_args=(--silent --output /dev/null --write-out '%{http_code}' --max-time 15
        --curves X25519MLKEM768 --resolve "$console:443:$PQ_PROXY")
    if [[ -n $PQ_CA_FILE ]]; then curl_args+=(--cacert "$PQ_CA_FILE"); fi

    pq_only "Caddy HTTPS" "$PQ_PROXY:443" "$console" X25519MLKEM768
    # Caddy offers Technitium only X25519MLKEM768, so a classical backend shows up as a 502.
    code=$(curl "${curl_args[@]}" "https://$console/" || true)
    if [[ $code == [23]?? ]]; then
        report PASS "Caddy to Technitium console: HTTP $code"
    else
        report FAIL "Caddy to Technitium console: HTTP $code"
    fi
    for group in X25519MLKEM768 SecP384r1MLKEM1024; do
        pq_only "Technitium DNS over TLS" "$PQ_DNS:853" "$dns" "$group"
        pq_only "Technitium DNS over HTTPS" "$PQ_DNS:443" "$dns" "$group"
    done
}

check_remote_tls() {
    section "Servers dcyclops connects to (probed from here; dcyclops offers them only PQ)"
    local addr
    for addr in 1.1.1.1:853 1.0.0.1:853; do
        if accepts "$addr" one.one.one.one X25519MLKEM768; then
            report PASS "Cloudflare DNS over TLS $addr: X25519MLKEM768"
        else
            report FAIL "Cloudflare DNS over TLS $addr: refuses X25519MLKEM768, dnsdist and Technitium can't resolve"
        fi
    done
    if accepts cdn.jsdelivr.net:443 cdn.jsdelivr.net X25519MLKEM768; then
        report PASS "Blocklist downloads (cdn.jsdelivr.net): X25519MLKEM768"
    else
        report FAIL "Blocklist downloads (cdn.jsdelivr.net): refuses X25519MLKEM768, Technitium's update fails"
    fi
}

check_sops() {
    section "sops recipients (.sops.yaml)"
    local recipient count=0
    while IFS= read -r recipient; do
        count=$((count + 1))
        if [[ $recipient == age1pq1* ]]; then
            report PASS "age recipient ${recipient:0:16}...: ML-KEM-768 with X25519"
        else
            report FAIL "age recipient ${recipient:0:16}...: classical X25519"
        fi
    done < <(grep -oE 'age1[a-z0-9]+' "$PQ_SOPS_CONFIG" || true)
    if ((count == 0)); then report FAIL "no age recipients found in $PQ_SOPS_CONFIG"; fi
}

check_not_enforced() {
    section "Preferred, not enforced (lego offers PQ first but would accept classical)"
    local host
    for host in "$PQ_ACME_HOST" api.cloudflare.com; do
        if accepts "$host:443" "$host" X25519MLKEM768; then
            report READY "$host accepts X25519MLKEM768; enforcing it needs a lego TLS-groups setting"
        else
            report WAIT "$host refuses X25519MLKEM768, so lego falls back to classical"
        fi
    done
}

check_classical() {
    section "Still classical (change these once the blocker is gone)"
    local addr sni sig key bytes gnutls_mlkem
    for addr in "$PQ_PROXY:443 technitium.$PQ_DOMAIN" "$PQ_DNS:853 dns.$PQ_DOMAIN"; do
        sni=${addr#* }
        addr=${addr% *}
        sig=$(signature_type "$addr" "$sni")
        if [[ -z $sig ]]; then
            report FAIL "certificate for $sni: no handshake with $addr"
        elif [[ $sig == *mldsa* ]]; then
            report PASS "certificate for $sni: $sig"
        else
            report CLASSICAL "certificate for $sni: $sig; needs Let's Encrypt to issue ML-DSA"
        fi
    done

    gnutls_mlkem=$(gnutls-cli --list | grep -ic mlkem || true)
    if ! ((gnutls_mlkem)); then
        report CLASSICAL "NTS (chrony to time.cloudflare.com): GnuTLS $(gnutls-cli --version | sed -n '1s/.* //p') has no ML-KEM"
    elif accepts time.cloudflare.com:4460 time.cloudflare.com X25519MLKEM768; then
        report READY "NTS: GnuTLS has ML-KEM and time.cloudflare.com accepts it; check chrony negotiates it"
    else
        report CLASSICAL "NTS: GnuTLS has ML-KEM, time.cloudflare.com refuses it"
    fi

    for key in $PQ_NIX_KEYS; do
        if ! bytes=$(base64 -d <<< "${key#*:}" 2> /dev/null | wc -c); then
            report FAIL "Nix signing key ${key%%:*}: not valid base64"
        elif ((bytes == 32)); then
            report CLASSICAL "Nix signing key ${key%%:*}: Ed25519; needs Nix to support ML-DSA"
        else
            report PASS "Nix signing key ${key%%:*}: $bytes-byte key, not Ed25519"
        fi
    done

    if accepts 9.9.9.9:853 dns.quad9.net X25519MLKEM768; then
        report READY "Quad9 accepts X25519MLKEM768; it can go back in dns-upstreams.nix"
    else
        report WAIT "Quad9 refuses X25519MLKEM768, so it stays out of dns-upstreams.nix"
    fi
}

check_stronger() {
    section "Stronger levels (ML-KEM-1024, ML-DSA-65/87)"
    if ssh -Q kex | grep -qi mlkem1024; then
        report READY "OpenSSH has ML-KEM-1024 key exchange"
    else
        report WAIT "OpenSSH $(ssh -V 2>&1 | cut -d, -f1) has no ML-KEM-1024 key exchange"
    fi
    if ssh -Q key | grep -qiE 'mldsa(65|87)'; then
        report READY "OpenSSH has ML-DSA-65 or -87 keys"
    else
        report WAIT "OpenSSH has no ML-DSA-65 or -87 keys"
    fi
    if accepts 1.1.1.1:853 one.one.one.one SecP384r1MLKEM1024; then
        report PASS "Cloudflare accepts SecP384r1MLKEM1024, which dnsdist and Technitium offer first"
    else
        report WAIT "Cloudflare refuses SecP384r1MLKEM1024, so ML-KEM-768 is used"
    fi
}

check_ssh
check_lan_tls
check_remote_tls
check_sops
check_not_enforced
check_classical
check_stronger
exit "$failed"
