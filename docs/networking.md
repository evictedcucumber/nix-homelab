# Networking

| Network         | Hosts                                | Path                                       |
| --------------- | ------------------------------------ | ------------------------------------------ |
| `172.16.1.0/24` | `dcyclops` (`.2`), `dev` (`.254`)    | Hyper-V **NixHomelabDev** internal vSwitch |

The VMs sit behind `NixHomelabNAT` on `172.16.0.0/16`, which
`just vm create` creates if it's missing. The Debian lab stays on `10.0.1.0/24` and
`10.0.2.0/24` behind its own `HomelabNAT` on `10.0.0.0/16`, and the scripts here never
change or remove any NAT. Each host holds the `.1` address of its VM's subnet as the
gateway, and `just vm create` stops if it can't set it. The VMs use static addresses because
internal switches have no DHCP.

Microsoft [supports only one NAT per host](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/setup-nat-network),
and warns that creating more leaves the system in an unknown state. Running both labs
is therefore unsupported, and `just vm create` warns when it finds another NAT. If VM
networking misbehaves with both in place, check `Get-NetNat` first. `just vm create`
also stops if another adapter has an address in `172.16.0.0/16`, because Windows picks
the WSL and Default Switch subnets from the same private range.

Nothing here changes NixOS-WSL itself, apart from a Hyper-V firewall rule that
`just vm forwarding enable` adds to block inbound connections to WSL from the lab subnets.
Its default route already goes through Windows, so it needs no routes of its own. `just` uses addresses directly, so it needs no
SSH config. Builds only add to the control node's Nix store, and every deploy activates
on its target.

After a NixOS-WSL restart, run `just vm forwarding enable` again, because Windows resets
forwarding on the WSL adapter.

## Internet access

`just vm create dcyclops` limits it to private ranges and a short allowlist of internet
endpoints, with Hyper-V port ACLs on its network adapter. Windows Firewall rules
don't apply, because they don't see traffic that WinNAT forwards. `just vm destroy` and
`just vm rebuild` remove the ACLs with the VM. `dev` has no ACLs and reaches the whole
internet; `just vm create dev` removes any it has. `LimitInternet` in `$VMConfigs` picks
which VMs are limited.

| Endpoint                                                               | Port              | For              |
| ---------------------------------------------------------------------- | ----------------- | ---------------- |
| `1.1.1.1`, `1.0.0.1`                                                   | TCP 853           | DNS over TLS     |
| `time.cloudflare.com`                                                  | TCP 4460, UDP 123 | NTS and NTP      |
| `api.cloudflare.com`                                                   | TCP 443           | DNS-01 challenge |
| `acme-v02.api.letsencrypt.org`, `acme-staging-v02.api.letsencrypt.org` | TCP 443           | Certificates     |

Only outbound connections to them are allowed, and the replies. Nothing from the internet can
open a connection to it. Everything to and from `10.0.0.0/8`, `172.16.0.0/12` and
`192.168.0.0/16` is allowed, so WSL and the LAN can still reach it. The same goes the other
way: a limited VM can reach every private range, including the Windows host, the LAN and,
unless the forwarding rule above blocks it, WSL. Whether WSL is really unreachable hasn't been
checked on a running VM.

Names are resolved through `1.1.1.1` each time `just vm create` runs. Let's Encrypt publishes
no addresses and may change them, so if certificate renewal starts failing, run
`just vm allowlist dcyclops`. It resolves the names again and reapplies the VM's port ACLs,
with no restart, ISO or reinstall. If it fails partway, the port denies all traffic until
you run it again. Keep the DNS addresses in `$InternetAllowlist`,
in `scripts/hyper-v/create-nix-vm.ps1`, in step with `modules/nixos/dns-upstreams.nix`.

Show a VM's rules on Windows:

```powershell
Get-VM | Where-Object Name -eq '[nix] dcyclops.homelab.zezura.cc' | Get-VMNetworkAdapter | Get-VMNetworkAdapterExtendedAcl
```

## SSH host keys

`just` keeps host keys in `~/.ssh/known_hosts.d/<address>`, one file per address, and never
touches `~/.ssh/known_hosts`. It refuses a host whose key is unknown or has changed. The
only way a key is pinned is `just secrets-push <host>`: it fetches the key with
`ssh-keyscan`, shows its fingerprint, and writes the file only after you confirm it matches
`ssh-keygen -lf /etc/ssh/ssh_host_mldsa44_ed25519_key.pub` on the host's console.

A reinstall changes the key, so `just vm create` and `just vm rebuild` remove the old one.
After any install, run `just secrets-push <host>` before `just deploy`, `just reboot` or
`just vm compact`, which all fail until then.

## Service addresses

Technitium DNS Server and Caddy each have an address of their own on the
host's network:

| Service                                                  | Host number | `dcyclops`     |
| -------------------------------------------------------- | ----------- | -------------- |
| [Technitium](containers.md#technitium-dns-server)        | 100         | `172.16.1.100` |
| [Caddy](containers.md#caddy)                             | 101         | `172.16.1.101` |

Technitium also answers for names under `homelab.zezura.cc`: the host's own name is its
address, `dns.` is Technitium's (its DNS over TLS and HTTPS name), and `proxy.` and
`technitium.` are Caddy's. Each host's Technitium knows only its
own host's names. `technitium.` is proxied to Technitium's web
interface, over HTTPS with the wildcard certificate. Only clients that use Technitium for DNS
can resolve them.

Technitium answers on its address at 53 (plain), 853 (DNS over TLS) and 443 (DNS over HTTPS,
at `https://dns.homelab.zezura.cc/dns-query`). The two encrypted ones use a Let's Encrypt
[certificate](containers.md#certificate) for `dns.homelab.zezura.cc`, so connect by name, not
by IP. The other containers resolve through it over DNS over TLS.

A host sets only its network, as `lan.prefix = "172.16.1";`, and gets its own address (`.2`),
the gateway (`.1`) and each container's address from it. A container's module sets the last
octet once, as `containers.<name>.lan.hostNumber`. Without a `lan.prefix`, the container has
no address. `containers.<name>.lan.address` still overrides the derived address, but the host
then has to put it on an interface itself.

It is a second address on the host, not a separate interface, because containers only get
their [`ve-<name>` interface](containers.md#containers). The host forwards the service's ports from
private addresses to its container and drops everything else sent to the address, so SSH
stays on the host's own address, and the service doesn't answer on that one. With no
address, nothing outside the host can reach the service.
