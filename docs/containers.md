# Containers

`modules/containers/framework/` sets up
[NixOS containers](https://nixos.org/manual/nixos/stable/#ch-containers). Nothing changes
on a host until it declares one in its `configuration.nix`, which only needs a unique
address in `10.233.0.0/24` (the host is `10.233.0.1`), a unique `uid` in 3000-3999 and a
name of up to 11 characters.
Name it after its service: the name is also its hostname, under the host's domain, so
the one below is `web.homelab.zezura.cc` inside the container.

```nix
containers.web = {
  localAddress = "10.233.0.2";
  uid = 3001;
  config = {
    services.nginx.enable = true;
    networking.firewall.allowedTCPPorts = [ 80 ];
  };
};
```

The host's modules don't apply inside a container, so the SSH settings stop
at the host. Open a shell in one from the host:

```bash
sudo nixos-container root-login web
```

The framework also adds options to each container, besides the NixOS ones:

| Option                                | Effect                                                              |
| ------------------------------------- | ------------------------------------------------------------------- |
| `containers.<name>.lan`               | `address` and `ports`: forwards ports from the host's network, in a `<name>-dnat` nftables table |
| `containers.<name>.uid`               | Required, unique, 3000-3999: the UID and GID of the container's user on the host, and 1000 inside |
| `containers.<name>.dataDir`           | Path in the container that the host keeps at `/var/lib/<name>`, owned by that user |
| `containers.<name>.credentials`       | Sops secret ids, loaded into the container under the same names     |
| `containers.<name>.restartAlways`     | Restarts the container when it stops, true by default               |

Every container also imports `modules/containers/guest/base.nix`, which sets up its firewall,
log retention and minimal profile.

## Adding a container

1. Create `modules/containers/<name>/default.nix`, starting from an existing container such as `pihole`.
2. Pick an unused address in `10.233.0.0/24`, and set it as `localAddress`, and an unused `uid`
   from 3000-3999.
3. Add the directory to the imports in `modules/containers/default.nix`.
4. To reach it from the host's network, list its `lan.ports` and set
   `lan.hostNumber`, an unused last octet other than the host's (`2`) and the gateway's
   (`1`). A host with a `lan.prefix` then gets the address.

Each container has its own firewall, inside the container, which drops everything in and
out, including DNS. Outbound traffic has to pass both that firewall and the host's, so
allowing something on one side changes nothing until the other allows it too:

| To allow             | In the container's `config`                                  | On the host                                                        |
| -------------------- | ------------------------------------------------------------ | ------------------------------------------------------------------ |
| DNS                  | `containerFirewall.allowDns = true;`                         | Nothing, this opens it there too                                   |
| Outbound connections | `containerFirewall.extraOutputRules = "tcp dport 443 accept";` | `networking.firewall.extraForwardRules = ''iifname "ve-web" tcp dport 443 accept'';` |
| Inbound from the host | `networking.firewall.allowedTCPPorts = [ 80 ];`              | Nothing, the host can connect to its containers                    |
| Inbound from another container | `containerFirewall.allowFrom.web = [ 8080 ];`, in the destination, naming the source | Nothing, this opens the port there too and forwards only it, from only `web` |

Root in a container can flush that container's firewall, so treat it as policy for what
the container should do, and the host's rules as the limit on a compromised one. The host
always blocks the rest:

- A container's root isn't root on the host, and the host's Nix daemon doesn't trust it.
- A container can't reach other containers, except the TCP ports the destination lists in
  `containerFirewall.allowFrom` for that source, or forge its source address. It can't
  reach them through their `forwardPorts` either.
- A container that hasn't enabled DNS can't reach any port on the host. One that has can
  only reach port 53, and its lookups go over TLS. They do leave the host, so a
  compromised container could still smuggle data out through them.

A host rule like the one in the table also reaches the LAN. Add an `ip daddr` match to
limit it. Assertions stop a host from turning off `privateNetwork` or `privateUsers`, or
giving a container other network interfaces or extra capabilities.

A directory shared with `bindMounts` shows up as unowned, so keep a container's data in
its `dataDir` instead.

`forwardPorts` publishes a container's port on every host interface, without an
`allowedTCPPorts` entry on the host, though the container's firewall must still allow it.
Containers are declarative only: `nixos-container create` needs a build, and hosts don't
build.

## Pi-hole

`modules/containers/pihole/` runs Pi-hole on every host, in a container named `pihole` at
`10.233.0.2`. Clients reach it on its own address (see
[Service addresses](networking.md#service-addresses)).

| Service | Port |
| --- | --- |
| DNS | 53, UDP and TCP |
| Web interface | 443, with port 80 redirecting to it |

```bash
dig @172.16.0.3 pi.hole
```

The web interface is at `https://172.16.0.3/`, or `https://pi.hole/` for clients using
Pi-hole for DNS. Its certificate is self-signed, so browsers warn about it. The password
is `pihole-web-password` in `secrets/<host>.yaml`, so every start sets it again. Read it
with `sops -d --extract '["pihole-web-password"]' secrets/<host>.yaml`, and see
[Secrets and passwords](secrets.md#secrets-and-passwords) to change it. Settings are read-only in
the interface, because they come from this repo.

It starts on boot, and restarts if FTL or the container exits for any reason, until
stopped with `sudo systemctl stop container@pihole`. Check it from the host:

```bash
sudo nixos-container run pihole -- journalctl -u pihole-ftl
```

Pi-hole resolves through the host, so lookups leave over TLS like the host's own. Clients
still talk to it in plain DNS, and only from private addresses (`10.0.0.0/8`,
`172.16.0.0/12` and `192.168.0.0/16`). The host itself keeps using `dnsdist` directly, and
other containers can't reach Pi-hole.

It blocks the domains in
[Pi-hole Optimized Blocklists](https://github.com/zachlagden/Pi-hole-Optimized-Blocklists),
answering `0.0.0.0`. It uses `all_domains.txt`, the largest list, which leaves out adult
sites but can block some legitimate domains. Hosts can't download lists, so the list is a
flake input and arrives with each deploy. It stays as it is until you update it:

```bash
just update blocklist
```

Then run `just deploy <host>`, which reloads it. Lists added in the web interface can't be
downloaded either, for the same reason.
