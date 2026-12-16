# Networking

| Network         | Hosts                                | Path                                       |
| --------------- | ------------------------------------ | ------------------------------------------ |
| `172.16.1.0/24` | `dcyclops` (`.2`), `dev` (`.254`)    | Hyper-V **NixHomelabDev** internal vSwitch |

The VMs sit behind `NixHomelabNAT` on `172.16.0.0/16`, which
`just vm create` creates if it's missing. The Debian lab keeps its own `HomelabNAT` on
`10.0.0.0/16`, and the scripts here never change or remove any NAT.

Microsoft [supports only one NAT per host](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/setup-nat-network),
so running both labs is unsupported, and `just vm create` warns when it finds another NAT.
If VM networking misbehaves with both in place, check `Get-NetNat` first. WSL can also
clash with the NAT: if WSL picks a `172.16.x` subnet before the NAT and switch exist,
`just vm create` stops. Free that subnet, such as by restarting WSL, then run it again.

Run `just vm forwarding enable` to turn on forwarding for the lab switches and the WSL
adapter (see its help for what it changes). Run it again after a WSL restart.

## Internet access

`just vm create dcyclops` limits it to the LAN, WSL and a short allowlist of internet
endpoints (`$InternetAllowlist` in `scripts/hyper-v/create-nix-vm.ps1`), with Hyper-V port
ACLs on its network adapter. `dev` has no ACLs. `LimitInternet` in `$VMConfigs` picks which
VMs are limited.

The LAN and WSL are the ranges in `modules/nixos/lan-sources.nix`: `192.168.1.0/24` and
`172.16.0.0/12`. They are also the only ones that can reach the hosts' SSH and services.
A limited VM can reach both, including the Windows host.
`just vm forwarding enable` blocks WSL, but that hasn't been checked on a running VM.

Names are resolved when `just vm create` runs. If certificate renewal starts failing because
Let's Encrypt changed addresses, run `just vm allowlist dcyclops`.

## SSH host keys

After any install, [push the key](manual-setup.md#push-the-key-and-deploy) before
`just deploy`, `just reboot` or `just vm compact`, which all fail until then.

## Service addresses

Technitium DNS Server and Caddy each have an address of their own on the
host's network:

| Service                                                  | Host number | `dcyclops`     |
| -------------------------------------------------------- | ----------- | -------------- |
| [Technitium](containers.md#technitium-dns-server)        | 100         | `172.16.1.100` |
| [Caddy](containers.md#caddy)                             | 101         | `172.16.1.101` |

Technitium also answers for names under `homelab.zezura.cc`: the host's own name is its
address, `dns.` is Technitium's (its DNS over TLS and HTTPS name), and `proxy.`,
`technitium.`, `id.` and `grafana.` are Caddy's (see [Caddy](containers.md#caddy)). Each host's Technitium knows
only its own host's names. Only clients that use Technitium for DNS can resolve them.

For Technitium's ports, DNS over HTTPS URL and certificate, see
[Technitium DNS Server](containers.md#technitium-dns-server). The other containers resolve
through it over DNS over TLS.

A host sets only its network, as `lan.prefix = "172.16.1";`, and each container's module sets
its last octet once, as `containers.<name>.lan.hostNumber`. Without a `lan.prefix`, the
container has no address and nothing outside the host can reach the service.
