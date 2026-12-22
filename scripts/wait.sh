#!/usr/bin/env bash
# Waits until a host and each of its containers have finished starting, then shows whether each
# runs with no failed units. Read-only. Exits 1 if any has failed units or is still starting
# after the timeout.
# Needs ssh and NIX_SSHOPTS from just. Asks for the deploy user's sudo password once, as only root
# can read a container's systemd.
set -euo pipefail

cd "$(dirname "$0")/.."
# shellcheck source=/dev/null
source scripts/lib.sh

usage="usage: $0 <host> [timeout-seconds]"
case "${1:-}" in
    -h | --help)
        echo "$usage"
        exit 0
        ;;
esac
[[ $# -ge 1 && $# -le 2 && -n $1 ]] || {
    echo "$usage" >&2
    exit 2
}

user=${DEPLOY_USER:-captain}
: "${NIX_SSHOPTS:?run this through just, which sets it}"

host=$1
timeout=${2:-300}
[[ $timeout =~ ^[1-9][0-9]*$ ]] || {
    echo "error: timeout must be a whole number of seconds" >&2
    exit 2
}
address=$(scripts/deploy.sh address "$host")

# Runs on the host as root.
wait_all() {
    local end=$((SECONDS + $1)) status=0 machine
    check() {
        local name=$1 left state code failed
        shift
        left=$((end - SECONDS))
        ((left > 0)) || left=1
        state=$(timeout "$left" systemctl "$@" is-system-running --wait 2> /dev/null) && code=0 || code=$?
        state=$(plain <<< "$state")
        [ "$code" -ne 124 ] || state="still starting"
        if [ "$state" = running ]; then
            printf '%-12s running\n' "$name"
            return
        fi
        status=1
        failed=$(systemctl "$@" --failed --plain --no-legend 2> /dev/null | awk '{print $1}' | plain | paste -sd ' ')
        printf '%-12s %s, failed: %s\n' "$name" "${state:-unreachable}" "${failed:-none}"
    }
    check host
    for machine in $(machinectl list --no-legend | awk '{print $1}' | plain); do
        check "$machine" -M "$machine"
    done
    return "$status"
}

end=$((SECONDS + timeout))
echo "Waiting for $host to be reachable..."
# shellcheck disable=SC2086 # NIX_SSHOPTS holds several options
until ssh -n -o ConnectTimeout=5 $NIX_SSHOPTS -- "$user@$address" true 2> /dev/null; do
    ((SECONDS < end)) || {
        echo "error: $host is unreachable after ${timeout}s" >&2
        exit 1
    }
    sleep 5
done

left=$((end - SECONDS))
((left > 0)) || left=1
echo "Waiting up to ${left}s for $host and its containers to finish starting..."
# shellcheck disable=SC2086,SC2029 # NIX_SSHOPTS holds several options; the command is meant to expand here
ssh -t $NIX_SSHOPTS -- "$user@$address" \
    "sudo bash -c $(printf '%q' "$(declare -f plain wait_all); wait_all $left")"
