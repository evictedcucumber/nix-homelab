# Networking

| Network          | Host                  | Path                                    |
| ---------------- | --------------------- | --------------------------------------- |
| `172.16.0.0/24`  | tcyclops (test, `.2`) | Hyper-V **NixHomelab** internal vSwitch |
| `172.16.1.0/24`  | dcyclops (dev, `.2`)  | Hyper-V **NixHomelabDev** internal vSwitch |

Both VMs sit behind `NixHomelabNAT` on `172.16.0.0/16`, which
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

Nothing here changes NixOS-WSL itself. Its default route already goes through Windows,
so it needs no routes of its own. `just` uses addresses directly, so it needs no
SSH config. Builds only add to the control node's Nix store, and every deploy activates
on its target.

After a NixOS-WSL restart, run `just vm forwarding enable` again, because Windows resets
forwarding on the WSL adapter.

## SSH host keys

`just` keeps host keys in `~/.ssh/known_hosts.d/<address>`, one file per address, and never
touches `~/.ssh/known_hosts`. It refuses a host whose key is unknown or has changed. The
only way a key is pinned is `just secrets-push <host>`: it fetches the key with
`ssh-keyscan`, shows its fingerprint, and writes the file only after you confirm it matches
`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` on the host's console.

A reinstall changes the key, so `just vm create` and `just vm rebuild` remove the old one.
After any install, run `just secrets-push <host>` before `just deploy`, `just reboot` or
`just vm compact`, which all fail until then.

## Service addresses

Technitium DNS Server and Nginx Proxy Manager each have an address of their own on the
host's network:

| Service                                                  | Host number | `tcyclops`     | `dcyclops`     |
| -------------------------------------------------------- | ----------- | -------------- | -------------- |
| [Technitium](containers.md#technitium-dns-server)        | 100         | `172.16.0.100` | `172.16.1.100` |
| [Nginx Proxy Manager](containers.md#nginx-proxy-manager) | 101         | `172.16.0.101` | `172.16.1.101` |

Technitium also answers for names under `homelab.zezura.cc`: the host's own name is its
address, `dns.` is Technitium's (its DNS over TLS and HTTPS name), and `proxy.`,
`technitium.` and `nginx.` are Nginx Proxy Manager's. Each host's Technitium knows only its
own host's names. The last two are proxied to the Technitium and Nginx Proxy Manager web
interfaces, over HTTPS with the wildcard certificate. Only clients that use Technitium for DNS
can resolve them.

Technitium answers on its address at 53 (plain), 853 (DNS over TLS) and 443 (DNS over HTTPS,
at `https://dns.homelab.zezura.cc/dns-query`). The two encrypted ones use a Let's Encrypt
[certificate](containers.md#certificate) for `dns.homelab.zezura.cc`, so connect by name, not
by IP. The other containers resolve through it over DNS over TLS.

A host sets only its network, as `lan.prefix = "172.16.0";`, and gets its own address (`.2`),
the gateway (`.1`) and each container's address from it. A container's module sets the last
octet once, as `containers.<name>.lan.hostNumber`. Without a `lan.prefix`, the container has
no address. `containers.<name>.lan.address` still overrides the derived address, but the host
then has to put it on an interface itself.

It is a second address on the host, not a separate interface, because containers only get
their [`ve-<name>` interface](containers.md#containers). The host forwards the service's ports from
private addresses to its container and drops everything else sent to the address, so SSH
stays on the host's own address, and the service doesn't answer on that one. With no
address, nothing outside the host can reach the service.
