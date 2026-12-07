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

`just vm forwarding enable` turns on forwarding for the lab switches and the WSL adapter,
and adds a Hyper-V firewall rule that blocks inbound connections to WSL from the lab
subnets. Nothing else changes NixOS-WSL: its default route already goes through Windows.
After a NixOS-WSL restart, run it again, because Windows resets forwarding on the WSL
adapter.

## Internet access

`just vm create dcyclops` limits it to private ranges and a short allowlist of internet
endpoints (`$InternetAllowlist` in `scripts/hyper-v/create-nix-vm.ps1`), with Hyper-V port
ACLs on its network adapter. `dev` has no ACLs. `LimitInternet` in `$VMConfigs` picks which
VMs are limited. Keep the DNS addresses in the allowlist in step with
`modules/nixos/dns-upstreams.nix`.

A limited VM can reach every private range, including the Windows host, the LAN and, unless
the forwarding rule above blocks it, WSL. Whether WSL is really unreachable hasn't been
checked on a running VM.

Names are resolved when `just vm create` runs. If certificate renewal starts failing because
Let's Encrypt changed addresses, run `just vm allowlist dcyclops`.

## SSH host keys

After any install, run `just secrets-push <host>` before `just deploy`, `just reboot` or
`just vm compact`, which all fail until then. See
[manual-setup.md](manual-setup.md#push-the-key-and-deploy) for how a key is pinned.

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
