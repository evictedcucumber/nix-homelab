# The user that recipes log in as on a host, which has sudo
ssh_user := "captain"
ssh_key := "~/.ssh/nix-homelab-control-node.key"
export DEPLOY_USER := ssh_user
signing_key := "~/.config/nix-homelab/signing.key"

# Offer only the control node's key. Keep host keys in their own directory, one file per
# address, so ~/.ssh/known_hosts is left untouched. Unknown and changed keys are refused: a
# key is only pinned by 'just secrets-push', after its fingerprint is checked on the host's
# console. Connections to a host share one for a minute, so a deploy stays under the host's
# SSH rate limit. Dead connections are dropped after about a minute.
export NIX_SSHOPTS := "-i " + ssh_key + " -o IdentitiesOnly=yes -o UserKnownHostsFile=~/.ssh/known_hosts.d/%h -o StrictHostKeyChecking=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -o ControlMaster=auto -o ControlPath=~/.ssh/nix-homelab-%C -o ControlPersist=60"

# PowerShell 7, such as "/mnt/c/Program Files/PowerShell/7/pwsh.exe" for the MSI install,
# or empty for the MSIX install from winget or the Microsoft Store
pwsh := ""

# A command rather than a value, so only the recipes that need it ask Windows for the MSIX path
_pwsh := if pwsh != "" { quote(pwsh) } else { '"$(wslpath -u "$(cd /mnt/c && /mnt/c/Windows/System32/cmd.exe /d /c echo %LOCALAPPDATA% | tr -d "\r")")/Microsoft/WindowsApps/pwsh.exe"' }

# Where ISOs go, or empty for the Windows Downloads folder
iso_dir := ""

# A command rather than a value, so only the recipes that need it start PowerShell
downloads := 'p="$(' + _pwsh + " -NoProfile -NonInteractive -Command \"(New-Object -ComObject Shell.Application).Namespace('shell:Downloads').Self.Path\" | tr -d '\\r')\" && [ -n \"$p\" ] && wslpath -u \"$p\""
elevated := _pwsh + ' -NoProfile -ExecutionPolicy Bypass -File "$(wslpath -wa scripts/hyper-v/run-elevated.ps1)"'

# List available recipes
default:
    @{{ just_executable() }} --list

# Format all files
fmt:
    nix fmt

# Run the pre-commit hook's checks on every file, without committing
pre-commit:
    lefthook run pre-commit --all-files

# Check formatting and evaluate every host and output
check:
    nix flake check

# Update all flake inputs, or only the one named
update input="":
    nix flake update {{ input }}

# Build a host's system closure without activating it
[arg("host", pattern="[a-z][a-z0-9-]*")]
build host:
    nix build .#nixosConfigurations.{{ host }}.config.system.build.toplevel

# Build locally, sign, copy and activate on the remote host, then offer a reboot if it needs one
[arg("host", pattern="[a-z][a-z0-9-]*")]
deploy host: _known-hosts-dir && (_offer-reboot host)
    scripts/deploy.sh switch {{ host }}

# Activate on the remote host until its next reboot, to try a risky change
[arg("host", pattern="[a-z][a-z0-9-]*")]
deploy-test host: _known-hosts-dir
    scripts/deploy.sh test {{ host }}

# Reboot the host, which also drops a deploy-test
[arg("host", pattern="[a-z][a-z0-9-]*")]
reboot host: _known-hosts-dir
    address=$(scripts/deploy.sh address {{ host }}) && ssh -t $NIX_SSHOPTS "{{ ssh_user }}@$address" sudo systemctl reboot --when=+2s

# Show each host's SSH reachability, drift from the repo, failed units and certificate days left; exit 1 if one is unreachable or has failed units
status: _known-hosts-dir
    scripts/status.sh

# Build a VM's unattended-install ISO into out, by default Windows Downloads; booting it wipes the VM's disk
[arg("host", pattern="[a-z][a-z0-9-]*")]
iso host out=iso_dir:
    nix build .#{{ host }}-iso --out-link result-{{ host }}-iso
    dir="{{ out }}"; dir="${dir:-$({{ downloads }})}" && install -D -m 644 result-{{ host }}-iso/iso/*.iso "$dir/{{ host }}-nix-auto.iso"

# Manage a Hyper-V VM after a UAC prompt: create, rebuild or destroy dcyclops or dev, compact or re-apply the internet allowlist of dcyclops, or enable or disable forwarding
[arg("action", pattern="create|rebuild|destroy|compact|allowlist|forwarding")]
vm action *args:
    @{{ just_executable() }} iso_dir="{{ iso_dir }}" ssh_user="{{ ssh_user }}" ssh_key="{{ ssh_key }}" pwsh="{{ pwsh }}" _vm-{{ action }} {{ args }}

# Create the deploy signing key if missing, and write its public half to keys/
signing-key:
    #!/usr/bin/env bash
    set -euo pipefail
    key={{ signing_key }}
    dir=$(dirname "$key")
    tmp=
    pub_tmp=
    trap 'rm -f "$tmp" "$pub_tmp"' EXIT
    if [ ! -s "$key" ]; then
        mkdir -p -m 700 "$dir"
        tmp=$(mktemp "$dir/.signing.XXXXXX")
        nix key generate-secret --key-name nix-homelab-1 > "$tmp"
        mv "$tmp" "$key"
        echo "Created $key. Back it up: see docs/manual-setup.md."
    fi
    pub_tmp=$(mktemp keys/.signing.XXXXXX)
    nix key convert-secret-to-public < "$key" > "$pub_tmp"
    chmod 644 "$pub_tmp"
    mv "$pub_tmp" keys/nix-homelab-signing.pub

# Restrict the control node's keys and pinned host keys to your user: 700 directories, 600 files
harden-keys:
    #!/usr/bin/env bash
    set -euo pipefail
    shopt -s nullglob
    admin=${SOPS_AGE_KEY_FILE:-$HOME/.config/sops/age/keys.txt}
    hosts=${NIX_HOMELAB_HOST_KEYS:-$HOME/.config/nix-homelab/hosts}
    signing={{ signing_key }}
    dirs=(~/.ssh ~/.ssh/known_hosts.d "$hosts")
    for f in "$admin" "$signing"; do
        if [ "$(dirname "$f")" = "$HOME" ]; then echo "Not changing $HOME itself, only $f" >&2; else dirs+=("$(dirname "$f")"); fi
    done
    files=({{ ssh_key }} "$admin" "$signing" "$hosts"/*.age ~/.ssh/known_hosts.d/*)
    for p in "${dirs[@]}" "${files[@]}"; do
        [ ! -e "$p" ] || [ -O "$p" ] || { echo "$p isn't owned by $(id -un): chown it, then run this again" >&2; exit 1; }
    done
    for d in "${dirs[@]}"; do [ ! -d "$d" ] || chmod -c 700 "$d"; done
    for f in "${files[@]}"; do [ ! -f "$f" ] || chmod -c 600 "$f"; done

# Scan a host's closure for known CVEs, built on this machine. Exit 2 means findings.
[arg("host", pattern="[a-z][a-z0-9-]*")]
vulnix host:
    #!/usr/bin/env bash
    set -euo pipefail
    out=$(nix build --no-link --print-out-paths .#nixosConfigurations.{{ host }}.config.system.build.toplevel)
    rc=0
    vulnix --closure --whitelist vulnix-whitelist.toml "$out" || rc=$?
    if [ "$rc" = 2 ]; then
        echo "vulnix: vulnerabilities reported above (exit 2); whitelist accepted ones in vulnix-whitelist.toml." >&2
    fi
    exit "$rc"

# Ask twice for each service password and the Cloudflare token, then create secrets/<host>.yaml encrypted for the admin key; never overwrites
[arg("host", pattern="[a-z][a-z0-9-]*")]
secrets-init host:
    scripts/secrets.sh init {{ host }}

# Once per host: create its fixed age key, encrypted for the admin key and stored outside the repo, and set it as the host's recipient
[arg("host", pattern="[a-z][a-z0-9-]*")]
secrets-keygen host:
    scripts/secrets.sh keygen {{ host }}

# Pin a host's SSH key after you check its fingerprint on the host's console, then install its age key; run after every install
[arg("host", pattern="[a-z][a-z0-9-]*")]
secrets-push host: _known-hosts-dir
    address=$(scripts/deploy.sh address {{ host }}) && scripts/secrets.sh push {{ host }} "$address"

# Ask for a login password twice, then write its yescrypt hash to users/<user>.hash for the repo
[arg("user", pattern="[a-z][a-z0-9_-]*")]
set-password user:
    #!/usr/bin/env bash
    set -euo pipefail
    IFS= read -r -s -p "New password for {{ user }}: " first; echo
    IFS= read -r -s -p "Repeat it: " second; echo
    [ "$first" = "$second" ] || { echo "The passwords differ" >&2; exit 1; }
    if [ "${#first}" -lt 15 ] || [[ ! $first =~ [A-Z] ]] || [[ ! $first =~ [a-z] ]] || [[ ! $first =~ [0-9] ]] || [[ ! $first =~ [^A-Za-z0-9] ]]; then
        echo "Use at least 15 characters with upper and lower case, a digit and a symbol: the hash is public, so only the password protects it" >&2
        exit 1
    fi
    mkdir -p users
    printf %s "$first" | mkpasswd --method=yescrypt --stdin > users/{{ user }}.hash.tmp
    mv users/{{ user }}.hash.tmp users/{{ user }}.hash
    echo "Wrote users/{{ user }}.hash. Run 'git add users/{{ user }}.hash' (flakes only see tracked files), commit it, then deploy to apply it."

# Delete local build result links
clean:
    rm -f result result-*

# Build a VM's ISO, create it, install, detach the ISO, start it, and forget its old host key
[arg("host", pattern="dcyclops|dev")]
[private]
_vm-create host *flags: (iso host iso_dir) _known-hosts-dir
    dir="{{ iso_dir }}"; dir="${dir:-$({{ downloads }})}" && {{ elevated }} "$(wslpath -wa scripts/hyper-v/create-nix-vm.ps1)" -VM {{ host }} -IsoPath "$(wslpath -wa "$dir/{{ host }}-nix-auto.iso")" -Start {{ flags }}
    @if [ {{ host }} != dev ]; then rm -f ~/.ssh/known_hosts.d/"$(scripts/deploy.sh address {{ host }})" && echo "{{ host }} has a new SSH host key, so it is no longer trusted and has no age key. Once it has booted, run 'just secrets-push {{ host }}' (compare the fingerprint on its console) and then 'just deploy {{ host }}'."; fi

[arg("host", pattern="dcyclops|dev")]
[private]
_vm-rebuild host: (_vm-create host "-Rebuild")

# Remove a VM with its disks, ISO and result link
[arg("host", pattern="dcyclops|dev")]
[private]
_vm-destroy host:
    {{ elevated }} "$(wslpath -wa scripts/hyper-v/create-nix-vm.ps1)" -VM {{ host }} -Destroy
    dir="{{ iso_dir }}"; dir="${dir:-$({{ downloads }})}" && rm -f "$dir/{{ host }}-nix-auto.iso"
    rm -f result-{{ host }}-iso

# Trim a VM's file systems, then shut it down, shrink its VHDX files and start it again
[arg("host", pattern="dcyclops")]
[private]
_vm-compact host: _known-hosts-dir
    @echo "Type {{ ssh_user }}'s sudo password on {{ host }}; nothing is shown while you do" >&2
    address=$(scripts/deploy.sh address {{ host }}) && ssh -t $NIX_SSHOPTS "{{ ssh_user }}@$address" sudo fstrim --all --verbose
    {{ elevated }} "$(wslpath -wa scripts/hyper-v/create-nix-vm.ps1)" -VM {{ host }} -Compact

# Re-resolve and re-apply a VM's internet allowlist, without restarting or reinstalling it
[arg("host", pattern="dcyclops")]
[private]
_vm-allowlist host:
    {{ elevated }} "$(wslpath -wa scripts/hyper-v/create-nix-vm.ps1)" -VM {{ host }} -Allowlist

# Enabling needs a re-run after a WSL restart
[arg("action", pattern="enable|disable")]
[private]
_vm-forwarding action *flags:
    {{ elevated }} "$(wslpath -wa scripts/hyper-v/interface-forwarding.ps1)" -Action {{ capitalize(action) }} {{ flags }}

# Only a new kernel, initrd, or kernel modules can't be activated by a switch
[arg("host", pattern="[a-z][a-z0-9-]*")]
[private]
_offer-reboot host:
    #!/usr/bin/env bash
    set -u
    address=$(scripts/deploy.sh address {{ host }}) || exit 0
    status=0
    ssh -n $NIX_SSHOPTS "{{ ssh_user }}@$address" 'for p in initrd kernel kernel-modules; do [ "$(readlink /run/booted-system/$p)" = "$(readlink /run/current-system/$p)" ] || exit 10; done' || status=$?
    case "$status" in
        0) exit 0 ;;
        10) ;;
        *) echo "Could not tell whether {{ host }} needs a reboot" >&2; exit 0 ;;
    esac
    read -r -p "{{ host }} needs a reboot for its new kernel or initrd. Reboot now? [y/N] " answer || answer=n
    case "$answer" in
        [yY] | [yY][eE][sS]) exec {{ just_executable() }} reboot {{ host }} ;;
        *) echo "Skipped. Run 'just reboot {{ host }}' when ready." ;;
    esac

[private]
_known-hosts-dir:
    @mkdir -p -m 700 ~/.ssh/known_hosts.d
