#!/usr/bin/env bash
# Shows each host's SSH reachability, whether it runs what the repo evaluates to, its failed
# systemd units, and the days left on the certificate its proxy serves. Read-only. Exits 1 if a
# managed host is unreachable or has failed units, or if its certificate settings can't be evaluated.
# Needs nix, ssh and openssl, and NIX_SSHOPTS from just.
set -euo pipefail

cd "$(dirname "$0")/.."
# shellcheck source=/dev/null
source scripts/lib.sh

case "${1:-}" in
    -h | --help)
        echo "usage: $0"
        exit 0
        ;;
esac
[ $# -eq 0 ] || {
    echo "usage: $0" >&2
    exit 2
}

user=${DEPLOY_USER:-captain}
: "${NIX_SSHOPTS:?run this through just, which sets it}"

# The domain, then the proxy's address if the host runs one.
# shellcheck disable=SC2016
host_info='c: "${c.networking.domain} ${toString (c.containers.proxy.lan.address or null)}\n"'

err=$(mktemp)
trap 'rm -f -- "$err"' EXIT

certificate_days() {
    local domain=$1 address=$2 end
    # The proxy serves one wildcard certificate for any name under the domain, so any such name works.
    end=$(timeout 10 openssl s_client -connect "$address:443" -servername "status.$domain" < /dev/null 2> /dev/null |
        openssl x509 -noout -enddate 2> /dev/null) || {
            echo "unreachable"
            return
        }
    echo "$((($(date -d "${end#notAfter=}" +%s) - $(date +%s)) / 86400)) days left"
}

check_host() {
    local host=$1 address out info domain proxy_address expected running units
    address=$(scripts/deploy.sh address "$host" 2> /dev/null) || {
        echo "  ssh:         not managed (no address, or SSH is off)"
        return 0
    }
    # shellcheck disable=SC2086,SC2029
    out=$(ssh -n -o BatchMode=yes -o ConnectTimeout=5 $NIX_SSHOPTS -- "$user@$address" \
        "set -o pipefail; readlink -f /run/current-system; systemctl --failed --plain --no-legend | awk '{print \$1}'" 2> "$err") || {
            echo "  ssh:         unreachable ($(tail -n 1 "$err" | plain))"
            return 1
        }
    echo "  ssh:         reachable"

    out=$(plain <<< "$out")
    running=$(head -n 1 <<< "$out")
    units=$(tail -n +2 <<< "$out" | paste -sd ' ')
    if expected=$(nix eval --raw ".#nixosConfigurations.$host.config.system.build.toplevel.outPath" 2> /dev/null); then
        if [ "$running" = "$expected" ]; then
            echo "  system:      matches the repo"
        else
            echo "  system:      differs from the repo"
        fi
    else
        echo "  system:      could not evaluate the repo"
    fi

    if [ -n "$units" ]; then
        echo "  failed:      $units"
    else
        echo "  failed:      none"
    fi

    info=$(nix eval --raw ".#nixosConfigurations.$host.config" --apply "$host_info") || {
        echo "  certificate: could not evaluate the repo"
        return 1
    }
    read -r domain proxy_address <<< "$info"
    if [ -n "$proxy_address" ]; then
        echo "  certificate: $(certificate_days "$domain" "$proxy_address")"
    fi
    [ -z "$units" ]
}

hosts=$(nix eval --raw .#nixosConfigurations --apply 'c: builtins.concatStringsSep "\n" (builtins.attrNames c) + "\n"')
status=0
while read -r host; do
    echo "$host"
    check_host "$host" || status=1
done <<< "$hosts"
exit "$status"
