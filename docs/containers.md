# Containers

`modules/containers/framework/` sets up
[NixOS containers](https://nixos.org/manual/nixos/stable/#ch-containers). Nothing changes
on a host until a container is listed in `modules/containers/default.nix`. Each one lives
in its own `modules/containers/<name>/`, imports `../framework`, and only needs a unique
address in `10.233.0.0/24` (the host is `10.233.0.1`), a unique `uid` in 3000-3999 and a
name of up to 11 characters, matching `[a-z][a-z0-9-]*`. Taken so far: `10.233.0.2` and
uid 3000 (`technitium`), and `10.233.0.3` and uid 3001 (`proxy`).
Name it after its service: the name is also its hostname, under the host's domain, so
the one below is `web.homelab.zezura.cc` inside the container.

```nix
{
  imports = [ ../framework ];

  containers.web = {
    localAddress = "10.233.0.4";
    uid = 3002;
    config = {
      services.nginx.enable = true;
      networking.firewall.allowedTCPPorts = [ 80 ];
    };
  };
}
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
| `containers.<name>.lan.hostNumber`    | Last octet of its LAN address on the host's `lan.prefix`, unique and not the host's or the gateway's. Without it the LAN can't reach it. Taken: 100 (`technitium`), 101 (`proxy`) |
| `containers.<name>.uid`               | Required, unique, 3000-3999: the UID and GID of the container's user on the host, and 1000 inside |
| `containers.<name>.dataDir`           | Path in the container that the host keeps at `/var/lib/container-data/<name>`, owned by that user. Must be a normalised absolute path with no `..` or trailing slash |
| `containers.<name>.credentials`       | Sops secret ids, loaded into the container under the same names     |
| `containers.<name>.restartAlways`     | Restarts the container when it stops, true by default               |

Every container also imports `modules/containers/guest/base.nix`, which sets up its firewall,
log retention and minimal profile.

## Adding a container

1. Create `modules/containers/<name>/default.nix`, starting from an existing container such as `technitium`.
2. Pick an unused address in `10.233.0.0/24`, and set it as `localAddress`, and an unused `uid`
   from 3000-3999.
3. Add the directory to the imports in `modules/containers/default.nix`.
4. To reach it from the host's network, list its `lan.ports` and set
   `lan.hostNumber`, an unused last octet other than the host's (`2`) and the gateway's
   (`1`). A host with a `lan.prefix` then gets the address. The host only forwards
   from private ranges to it, and the host itself can't reach a container through that
   address, so use the container's `10.233.0.x` one.
5. An assertion fails the build if the name matches a user or group the host already has,
   such as `media`, because they would merge. Rename the container.
6. If its web interface or dashboard needs a username, make it `lifepod`.

Each container has its own firewall, inside the container, which drops everything in and
out, except DNS to the host's `containerDns` container. Outbound traffic has to pass both
that firewall and the host's, so allowing something on one side changes nothing until the
other allows it too:

| To allow             | In the container's `config`                                  | On the host                                                        |
| -------------------- | ------------------------------------------------------------ | ------------------------------------------------------------------ |
| Outbound connections | `containerFirewall.extraOutputRules = "tcp dport 443 accept";` | `networking.firewall.extraForwardRules = ''iifname "ve-web" tcp dport 443 accept'';` |
| Inbound from the host | `networking.firewall.allowedTCPPorts = [ 80 ];`              | Nothing, the host can connect to its containers                    |
| Inbound from another container | `containerFirewall.allowFrom.web = [ 8080 ];`, in the destination, naming the source. TCP only | Nothing, this opens the port there too and forwards only it, from only `web` |

Root in a container can flush that container's firewall, so treat it as policy for what
the container should do, and the host's rules as the limit on a compromised one. The host
always blocks the rest:

- A container's root isn't root on the host, and the host's Nix daemon doesn't trust it.
- A container can't reach other containers, except the TCP ports the destination lists in
  `containerFirewall.allowFrom` for that source, or forge its source address. It can't
  reach them through their `forwardPorts` either.
- A container can't reach any port on the host. Its DNS goes to the `containerDns`
  container (Technitium) over strict DNS over TLS (TCP 853, checked against
  `dns.homelab.zezura.cc`), and that is the only thing it can reach in another container
  without `allowFrom`. Technitium itself uses its own server in plain DNS, and a container
  resolves nothing until Technitium has its [certificate](#certificate). The host drops
  new queries over 50 a second, with bursts of 100, from each container, so one can't flood
  the server the LAN also uses. Technitium sends back only answers and the ICMP errors they
  need. Its lookups do leave the host, so a compromised container could still smuggle data
  out through them.

A host rule like the one in the table also reaches the LAN. Add an `ip daddr` match to
limit it. Assertions stop a host from turning off `privateNetwork` or `privateUsers`, or
giving a container other network interfaces or extra capabilities.

A directory shared with `bindMounts` shows up as unowned, so keep a container's data in
its `dataDir` instead.

`forwardPorts` publishes a container's port on every host interface, without an
`allowedTCPPorts` entry on the host, though the container's firewall must still allow it.
Containers are declarative only: `nixos-container create` needs a build, and hosts don't
build.

## Technitium DNS Server

`modules/containers/technitium/` runs Technitium DNS Server on every host, in a container
named `technitium` at `10.233.0.2`. Clients reach it on its own address (see
[Service addresses](networking.md#service-addresses)).

| Service | Port |
| --- | --- |
| DNS | 53, UDP and TCP, plain |
| DNS over TLS | 853, with the [certificate](#certificate) |
| DNS over HTTPS | 443, at `https://dns.homelab.zezura.cc/dns-query` |
| Web interface | 53443 over HTTPS, with port 5380 redirecting to it. Only the proxy reaches it, at `https://technitium.homelab.zezura.cc` |

From another machine (`dig` isn't installed on the hosts):

```bash
dig @172.16.0.100 example.com
```

`kdig` (from `knot-dnsutils`) tests the encrypted ones:

```bash
kdig +tls-host=dns.homelab.zezura.cc @172.16.0.100 +tls example.com
```

The DNS ports are open to every private range by design. A client that checks the
certificate has to connect by the name `dns.homelab.zezura.cc`, not the IP. The web
interface isn't on the LAN address: use `https://technitium.homelab.zezura.cc`, through the
proxy, from a client that uses Technitium for DNS. Log in as `lifepod`. The server creates its user as `admin`, and the
settings unit renames it on the first start. The password is `technitium-admin-password` in
`secrets/<host>.yaml`, and the server only reads it on its first start. It won't start if
the secret is empty or has more than one line; a trailing newline is ignored. Changing the
secret later doesn't change the password: change it in the web interface first, as in the
[rotation order](manual-setup.md#service-passwords). You can set up 2FA in the web
interface.

Settings come from `dns-server.nix` and are applied through the API on every start by
`technitium-dns-server-settings`. Logs go to the journal, and the update check is off.
Check it from the host:

```bash
sudo nixos-container run technitium -- journalctl -u technitium-dns-server -u technitium-dns-server-settings
```

It forwards to Cloudflare (`1.1.1.1` and `1.0.0.1`) over DNS-over-TLS, directly from the
container rather than through the host. The container's firewall and a host forward rule
allow only TCP 853 to those addresses, plus TCP 443 to public addresses for the blocklists.
DNSSEC validation is on. Clients talk to it in plain DNS, DNS over TLS or DNS over HTTPS,
and only from private addresses (`10.0.0.0/8`, `172.16.0.0/12` and `192.168.0.0/16`). It
sets `containerDns`, so every container on the host, itself included, resolves through
`10.233.0.2`: the others with `systemd-resolved` over DNS over TLS. The host itself keeps
using `dnsdist` directly. Unlike `dnsdist`, Technitium forwards to Cloudflare only,
with no Quad9 fallback.

Blocking is on, with HaGeZi's Ultimate and Threat Intelligence Feeds lists and its list of
domains registered in the last 7 days, downloaded from jsDelivr every 24 hours. The URLs
are `blockListUrls` in `dns-server.nix`. To never block a domain, add it to `allowedDomains`
there. That list replaces the web interface's allowed list on every start.
The `homelab.zezura.cc` zone holds the host's own name (its LAN address, such as
`tcyclops.homelab.zezura.cc`), `dns` (Technitium's), and `proxy`, `technitium` and `nginx`
(Nginx Proxy Manager's), so the names resolve for every client that uses it. The
records are `records` in `default.nix`, and a name whose container has no LAN address is left
out. The unit deletes and recreates the zone on every start, so anything added to it in the
web interface is lost.
There is no query-log page, because it needs an app download, which the container can't
make.

### Certificate

`modules/containers/certificate.nix` gets two Let's Encrypt certificates on the host, with
`security.acme` and Cloudflare's DNS challenge: a wildcard for `*.homelab.zezura.cc`, for the
proxy, and one for `dns.homelab.zezura.cc` alone, for Technitium. So a compromised DNS server
can misdirect names, but can't pass for the proxied sites. Only the `_acme-challenge` TXT
records are public: no A records are ever created, and the token is
the `cloudflare-dns-api-token` [secret](secrets.md#secrets-and-passwords). The host's firewall
lets only the `acme` user (uid 399, pinned because the module gives it none) open HTTPS
connections, to public addresses, for the Cloudflare API and Let's Encrypt. It can't reach
Cloudflare's nameservers on port 53, so lego waits for the record in the host's own resolver
(`dnsdist`) instead of the authoritative ones. Neither covers `homelab.zezura.cc` itself, and
there is no email for expiry notices.

A host that is reinstalled often sets `certificate.staging = true`, as `dcyclops` does. Every
fresh install asks for new certificates, and Let's Encrypt allows only 5 a week for the same
name. Its [staging service](https://letsencrypt.org/docs/staging-environment/) allows far
more, but nothing trusts its certificates, so the host's containers trust its two roots
(`modules/letsencrypt-staging-roots/`) for DNS over TLS, and so does Firefox on the
[dev desktop](vms.md#the-dev-desktop). Other browsers show a warning for that host's names.

Each container that uses one has a host unit that hands it over (`certificate-handoff.nix`).
They run as root with only the rights to reach the container's directory and to give the
files, mode 0600, to the container's host user. They run at boot and after each renewal, and
only once Let's Encrypt has issued a certificate: until then the module's self-signed one is
ignored.

- `technitium-certificate` converts the `dns.` one to a PKCS #12 file with no password, which Technitium
  needs, and writes it atomically to `/var/lib/container-data/technitium/dns-tls.pfx`.
- `proxy-certificate` writes the wildcard's `fullchain.pem` and `privkey.pem`, atomically, to
  `tls/` in `/var/lib/container-data/proxy/`, for [Nginx Proxy Manager](#nginx-proxy-manager).

Check on the host:

```bash
sudo systemctl status acme-order-renew-homelab.zezura.cc acme-order-renew-dns.homelab.zezura.cc technitium-certificate proxy-certificate
```

## Nginx Proxy Manager

`modules/containers/proxy/` runs Nginx Proxy Manager on every host, in a container named
`proxy` at `10.233.0.3`. It's the `services.nginx-proxy-manager` module from the custom
nixpkgs, left at its defaults apart from the first admin login.

| Service | Port |
| --- | --- |
| Proxy hosts | 80 and 443, the latter with the [certificate](#certificate) |
| Admin web interface | 81, plain HTTP |

The admin interface is at `http://172.16.0.101:81/` on tcyclops. Log in as
`lifepod@homelab.zezura.cc`, because the app logs in by email. The password is
`nginx-proxy-manager-admin-password` in `secrets/<host>.yaml`, and the app only reads it on
its first start, when no user exists. Changing the secret later doesn't change the password:
change it in the web interface first, as in the
[rotation order](manual-setup.md#service-passwords).

On a client that uses Technitium for DNS it is also at `http://nginx.homelab.zezura.cc/`.

`nginx-proxy-manager-settings` applies this through the API on every start, as `lifepod`:

| Proxy host | Forwards to |
| --- | --- |
| `technitium.homelab.zezura.cc` | `https://10.233.0.2:53443`, Technitium's web interface, which the proxy container's firewall and Technitium's `allowFrom` open |
| `nginx.homelab.zezura.cc` | `http://127.0.0.1:81`, the admin interface |

Both are HTTPS on port 443 with the host's wildcard certificate, which the unit uploads
as a custom certificate named `*.homelab.zezura.cc`, reusing it on every run. Port 80
redirects to it. Until the host has handed the certificate over, they stay plain HTTP on
port 80, and the unit applies the rest. `nginx-proxy-manager-certificate` runs the unit
again when the host writes to `tls/`. The default site is `444`, so a request for
any other name gets no reply. Proxy hosts made in the web interface are left alone, but
one for either name above is overwritten. The unit needs the secret to be the current
admin password, like Technitium's, and stops without retrying when the login is rejected.

Check the logs from the host:

```bash
sudo nixos-container run proxy -- journalctl -u nginx-proxy-manager -u nginx-proxy-manager-nginx -u nginx-proxy-manager-prepare -u nginx-proxy-manager-settings -u nginx-proxy-manager-certificate
```

Its only outbound rules are TCP 53443 to Technitium, plus DNS, so it can't reach the
internet, so it can't get its own Let's Encrypt certificates. It resolves names through
Technitium. Allow outbound connections as in [Adding a container](#adding-a-container).
