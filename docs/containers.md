# Containers

`modules/containers/framework/` sets up
[NixOS containers](https://nixos.org/manual/nixos/stable/#ch-containers). Nothing changes
on a host until a container is listed in `modules/containers/default.nix`. Each one lives
in its own `modules/containers/<name>/` and imports `../framework`. The framework's options
(`lan`, `uid`, `dataDir`, `dataSubdirs`, `credentials`, `containerDns`) are described in the
option descriptions in `modules/containers/framework/*.nix`.

## Adding a container

1. Create `modules/containers/<name>/default.nix`, starting from an existing container such
   as `technitium`. Name it after its service, in up to 11 characters matching
   `[a-z][a-z0-9-]*`: the name is also its hostname, such as `web.homelab.zezura.cc`. It
   can't match a user or group the host has, such as `media`: an assertion fails the build.
2. Set an unused `localAddress` in `10.233.0.0/24` (the host is `10.233.0.1`) and an unused
   `uid` from 3000-3999. Never reuse a removed container's `uid`: its files on disk would
   belong to the new one.
3. Add the directory to the imports in `modules/containers/default.nix`.
4. To reach it from the host's network, list its `lan.ports` and set `lan.hostNumber`, an
   unused last octet other than the host's (`2`) and the gateway's (`1`). Its address is the
   host's `lan.prefix` plus that octet, and without a `lan.prefix` nothing outside the host
   can reach it. The host only forwards to it from the ranges in
   `modules/nixos/lan-sources.nix`, and can't reach the container through that address, so
   use its `10.233.0.x` one.
5. If its web interface needs a username, make it `lifepod`.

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

Open a shell in one from the host with `sudo nixos-container root-login web`. Containers
are declarative only: `nixos-container create` needs a build, and hosts don't build.

To remove one, delete its directory and its entry in `modules/containers/default.nix`, then
deploy. Its data in `/var/lib/container-data/<name>` stays until you delete it by hand.

## Allowing traffic

Each container has its own firewall, which drops everything in and out except DNS to the
`containerDns` container. Outbound traffic has to pass both that firewall and the host's,
so allowing something on one side changes nothing until the other allows it too:

| To allow             | In the container's `config`                                  | On the host                                                        |
| -------------------- | ------------------------------------------------------------ | ------------------------------------------------------------------ |
| Outbound connections | `containerFirewall.extraOutputRules = "tcp dport 443 accept";` | `networking.firewall.extraForwardRules = ''iifname "ve-web" tcp dport 443 accept'';` |
| Inbound from the host | `networking.firewall.allowedTCPPorts = [ 80 ];`              | Nothing, the host can connect to its containers                    |
| Inbound from another container | `containerFirewall.allowFrom.web = [ 8080 ];`, in the destination, naming the source. TCP only | Nothing, this opens the port there too and forwards only it, from only `web` |
| Outbound to the host | `containerFirewall.hostPorts = [ 8081 ];`. TCP only | Nothing, this opens the port on the host to this container only, on its own interface |

Root in a container can flush that container's firewall, so treat it as policy for what the
container should do, and the host's rules as the limit on a compromised one. A host rule
like the one in the table also reaches the LAN: add an `ip daddr` match to limit it.
Assertions stop a host from giving a container host privileges, such as `bindMounts` or
turning off `privateNetwork`. Keep a container's data in its `dataDir`, and reach it through
`lan.ports`.

A container with `credentials` doesn't start until all its secrets exist on the host. On a
fresh install it skips the start, and starts once [the key is pushed](manual-setup.md#push-the-key-and-deploy)
and the next deploy brings them.

## Technitium DNS Server

`modules/containers/technitium/` runs Technitium on every host, in a container named
`technitium` at `10.233.0.2`. Clients reach it on its own address (see
[Service addresses](networking.md#service-addresses)) at port 53 (plain DNS), 853 (DNS over
TLS) and 443 (DNS over HTTPS, at `https://dns.homelab.zezura.cc/dns-query`). The encrypted
ones need the [certificate](#certificate), so connect by the name, not the IP. From another
machine, `dig @172.16.1.100 example.com` tests plain DNS (`dig` isn't on the hosts), and
`kdig +tls-host=dns.homelab.zezura.cc @172.16.1.100 +tls example.com` the encrypted one.

The web interface isn't on the LAN address: use `https://technitium.homelab.zezura.cc`, through
the proxy, from a client that uses Technitium for DNS. Log in as `lifepod`, with
`technitium-admin-password` from `secrets/<host>.yaml`. To rotate it, follow
[Service passwords](manual-setup.md#service-passwords). Don't set up 2FA on the admin: the
settings unit logs in with the password only, so every later settings, zone and certificate
apply would fail.

The login page also has Sign in with SSO, through [Pocket ID](#pocket-id): members of its
`technitium_admins` group become administrators, and leaving the group takes that away at
the next sign-in. The password login above doesn't change.

Settings come from `dns-server.nix`, and the `homelab.zezura.cc` zone from `records` in
`default.nix`. A unit applies both through the API on every start, so anything added in the
web interface is lost. To never block a domain, add it to `allowedDomains` in
`dns-server.nix`. It sets `containerDns`, so every container on the host resolves through
it. Check it from the host:

```bash
sudo nixos-container run technitium -- journalctl -u technitium-dns-server -u technitium-dns-server-settings
```

### Certificate

`modules/containers/certificate.nix` gets one Let's Encrypt wildcard certificate for
`*.homelab.zezura.cc` on the host with Cloudflare's DNS challenge (the token is the
`cloudflare-dns-api-token` [secret](secrets.md)). The proxy and Technitium both serve it, and a
unit per container hands it over at boot and after each renewal. Check on the host:

```bash
sudo systemctl status acme-order-renew-homelab.zezura.cc technitium-certificate proxy-certificate
```

A host that is reinstalled often sets `certificate.staging = true`, as `dcyclops` does,
because Let's Encrypt allows only 5 certificates a week for the same name. Nothing trusts
staging certificates, so the host's containers trust its roots
(`modules/letsencrypt-staging-roots/`), and so does Firefox on the
[dev desktop](vms.md#the-dev-desktop). Other browsers show a warning.

## Caddy

`modules/containers/proxy/` runs Caddy on every host, in a container named `proxy` at
`10.233.0.3`, with no admin interface or password. It serves `*.homelab.zezura.cc` over
HTTPS (TLS 1.3 with X25519MLKEM768 only) with the wildcard certificate and forwards
`technitium.homelab.zezura.cc` to Technitium's web interface, `id.homelab.zezura.cc` to
[Pocket ID](#pocket-id) and `grafana.homelab.zezura.cc` to [Grafana](#grafana). Any other name
is aborted with no reply.

To proxy another name, add a `@name host ...` matcher and a `handle` block to the site's
`extraConfig` in `modules/containers/proxy/default.nix`. For a new name, also add a record to
`addresses` in `modules/containers/technitium/default.nix`. Then deploy. Its only outbound
rules are TCP 53443 to Technitium and 8443 to Pocket ID and Grafana, plus DNS: allow more as in [Allowing traffic](#allowing-traffic).

Check the logs from the host:

```bash
sudo nixos-container run proxy -- journalctl -u caddy -u caddy-certificate
```

## Pocket ID

`modules/containers/pocket-id/` runs [Pocket ID](https://pocket-id.org), an OpenID Connect
provider with passkey logins, in a container named `pocket-id` at `10.233.0.4`. It is at
`https://id.homelab.zezura.cc` through the proxy, which reaches a Caddy in the container over
TLS 1.3 with X25519MLKEM768 only. It has no address on the LAN and no outbound rules. Sign-ups
are off, analytics and update checks are disabled.

A unit creates the admin user `lifepod` (email `lifepod@homelab.zezura.cc`, a login name rather
than a mailbox) and, for Technitium and Grafana, a group with that user in it
(`technitium_admins`, `grafana_admins`) and a client with `technitium-sso-client-secret` or
`grafana-sso-client-secret` as its secret, on every start. Each gets the same secret. Creating the user also closes `/setup`, where the first visitor would become admin. The
other secrets are `pocket-id-encryption-key`, which encrypts its database, so losing it loses
the stored keys, and `pocket-id-api-key`, which the unit authenticates with and which is
admin-equivalent. See [Secrets](secrets.md).

The user has no passkey yet. After the first deploy, and after every reinstall, which wipes
Pocket ID's database, get a one-time login link, open it within 30 minutes and register a
passkey. Then use Sign in with SSO on Technitium, or open Grafana:

```bash
just passkey dcyclops
```

The same command gives a new link if the passkey is lost. Technitium and Grafana reach
`id.homelab.zezura.cc` through the proxy's address on the LAN, which the host forwards to the
proxy only for the containers its `allowFrom` names, and the proxy lets them fetch only the
sign-in configuration, keys, pushed sign-in request, token and userinfo.

```bash
sudo nixos-container run pocket-id -- journalctl -u pocket-id -u pocket-id-provision -u caddy
```

## Prometheus

`modules/containers/prometheus/` runs [Prometheus](https://prometheus.io) in a container named
`prometheus` at `10.233.0.5`. It scrapes every 15 seconds, over TLS 1.3 with X25519MLKEM768, the
host's cAdvisor (`modules/nixos/cadvisor.nix`), which reports the host's and each container's
CPU, memory, network and disk IO, and itself, and keeps 15 days. It has no address on the LAN
and no proxy name: only [Grafana](#grafana) reaches it, through a Caddy in the container, and
its only outbound rule is TCP 8081 to the host for cAdvisor. Its data is in
`/var/lib/container-data/prometheus`.

```bash
sudo nixos-container run prometheus -- journalctl -u prometheus -u caddy
```

## Grafana

`modules/containers/grafana/` runs [Grafana](https://grafana.com/oss/grafana/) in a container
named `grafana` at `10.233.0.6`. It is at `https://grafana.homelab.zezura.cc` through the proxy,
which reaches a Caddy in the container over TLS 1.3 with X25519MLKEM768 only. Sign in is only
with Pocket ID, as the `lifepod` user once its [passkey](#pocket-id) is registered, and members
of the `grafana_admins` group are Grafana admins. There is no local login and no sign-up, and
analytics, update checks and gravatar are off. Its outbound rules are TCP 9443 to Prometheus and
443 to the proxy's LAN address, for Pocket ID.

The Prometheus data source and the dashboards are provisioned from Nix, so changes in the web
interface are lost: edit `modules/containers/grafana/dashboards.nix` instead. There is a Host
dashboard, which also shows whether the scrapes work, and one per container, each with its
uptime, CPU, memory, network and disk IO. The secrets are
`grafana-sso-client-secret` and `grafana-secret-key`, which encrypts what Grafana stores, so
losing it loses the stored secrets. See [Secrets](secrets.md).

```bash
sudo nixos-container run grafana -- journalctl -u grafana -u caddy
```
