# Post-quantum cryptography

Which parts of the lab use post-quantum (PQ) cryptography, which can't yet, and what each
one is waiting on. After a flake update, check the [Waiting on](#still-classical) column and
move a row to [Done](#done) once you migrate it.

Last checked on 2026-12-06, against these versions on `dcyclops`: OpenSSH 10.6p2, OpenSSL
3.5.9, GnuTLS 3.8.13, Caddy 2.11.9 (Go 1.27.4), age 1.3.2, sops 3.13.3, chrony 4.9, dnsdist
2.1.3, Technitium 15.6.2, lego 5.6.0 and Nix 2.35.6.

## Done

| What | Uses | Set in |
| --- | --- | --- |
| SSH key exchange, on the hosts and from `just` | `mlkem768x25519-sha256` and `sntrup761x25519-sha512` only | `modules/nixos/common.nix`, `justfile` |
| SSH host and login keys | `ssh-mldsa44-ed25519` only | `modules/nixos/common.nix`, `scripts/secrets.sh`, `justfile` |
| sops secrets and host age keys | `age1pq1` keys (ML-KEM-768 with X25519) | `scripts/secrets.sh`, `.sops.yaml` |
| HTTPS to Caddy, and Caddy to Technitium | TLS 1.3 with X25519MLKEM768 only | `modules/containers/proxy/default.nix` |
| `dnsdist` to Cloudflare | TLS 1.3 with SecP384r1MLKEM1024 or X25519MLKEM768 only | `modules/nixos/dns.nix`, `modules/nixos/openssl-pq.cnf` |
| All of Technitium's TLS: upstream, blocklist downloads, DNS over TLS and HTTPS, web interface | Same as `dnsdist` | `modules/containers/technitium/dns-server.nix`, `modules/nixos/openssl-pq.cnf` |
| Containers' DNS to Technitium | X25519MLKEM768, which Technitium requires | `modules/containers/framework/network.nix` |

`openssl-pq.cnf` applies to every TLS connection of the service that loads it, so a
blocklist host or LAN client without ML-KEM can't connect to Technitium.

## Preferred, not enforced

| What | Today | To enforce |
| --- | --- | --- |
| Certificate issuing (lego to Let's Encrypt and the Cloudflare API) | Go's default offers X25519MLKEM768 first; servers not checked | Needs a lego setting for TLS groups |

## Still classical

| What | Uses | Waiting on | To migrate |
| --- | --- | --- | --- |
| TLS certificates | ECDSA P-384 from Let's Encrypt, the strongest key it signs | Let's Encrypt issuing ML-DSA or Merkle Tree Certificates, planned for around 2027, and lego and Caddy supporting them | Set `keyType` in `modules/containers/certificate.nix` |
| NTS (`chrony` to `time.cloudflare.com`) | Classical TLS key exchange | GnuTLS in nixpkgs built with ML-KEM, and `time.cloudflare.com` accepting it | Check that `chrony` negotiates it, then update [networking.md](networking.md) |
| Nix store signing | Ed25519 | Nix supporting ML-DSA signatures (Determinate Nix has them behind the experimental `cnsa` feature) | New keys with `just signing-key`, and `trusted-public-keys` in `modules/nixos/common.nix` |
| Quad9 as a second DNS provider | Removed | Quad9 accepting X25519MLKEM768 on port 853 | Add it back to `modules/nixos/dns-upstreams.nix` and the firewall rule in `scripts/hyper-v/create-nix-vm.ps1` |

## Stronger levels waiting

ML-KEM-768 and ML-DSA-44 are in use. These would move to the stronger ML-KEM-1024 or ML-DSA-65
and -87 once the other side supports them.

| What | Waiting on | To migrate |
| --- | --- | --- |
| SSH | OpenSSH adding ML-KEM-1024 key exchange or ML-DSA-65/87 keys (10.6 has neither) | `modules/nixos/common.nix`, `justfile`, `scripts/secrets.sh`, and new keys |
| Caddy | Caddy naming SecP384r1MLKEM1024 in `curves` (Go supports it) | `modules/containers/proxy/default.nix` |
| `dnsdist` and Technitium to Cloudflare | Cloudflare accepting SecP384r1MLKEM1024. It's offered first already, so nothing to change | Nothing |
| age | age adding a stronger post-quantum recipient type | `scripts/secrets.sh` and new keys |

## Not yet checked on a host

These were tested on the control node with the host's packages, or not at all. Check them
after the next deploy and move them up when they pass.

| What | Known so far | Check on the host |
| --- | --- | --- |
| Containers' DNS to Technitium | Not tested. `systemd-resolved` uses OpenSSL 3.5.9, which offers X25519MLKEM768 by default | `resolvectl query example.com` in a container, and `journalctl -u systemd-resolved` for TLS errors |
| Technitium to Cloudflare | Resolves with `openssl-pq.cnf` and fails when the file allows only ML-KEM-1024, so it uses ML-KEM-768. The group itself wasn't seen | A query that misses the cache, and Technitium's log |
| `dnsdist`'s health check | With a key share for each group there's no extra round trip, so the handshake fits its 1-second timeout | `journalctl -u dnsdist` for the upstream going down and up |
| Blocklist downloads | All six lists downloaded with curl and `openssl-pq.cnf`, over X25519MLKEM768. jsDelivr spreads traffic over several CDNs, so one without ML-KEM would make a download fail | Technitium's log after its daily update |

## Not affected

- Password hashes (yescrypt) have no public key to break. A quantum computer only speeds up
  guessing, which long random passwords already resist. They are also encrypted in the sops
  files with the post-quantum age keys.
- Symmetric ciphers and hashes (AES-256-GCM, ChaCha20-Poly1305, SHA-2) stay safe at 256 bits.

## Checking

Version of a package on a host:

```bash
nix eval --raw .#nixosConfigurations.dcyclops.pkgs.openssh.version
```

Whether a TLS server accepts a PQ-only handshake, which prints
`Negotiated TLS1.3 group: X25519MLKEM768` if it does. For NTS, use
`time.cloudflare.com:4460` and add `-alpn ntske/1`:

```bash
nix shell .#nixosConfigurations.dcyclops.pkgs.openssl -c openssl s_client -connect dns.quad9.net:853 -groups X25519MLKEM768 -brief < /dev/null
```

Whether the host's GnuTLS has ML-KEM, which prints a number above 0 if it does:

```bash
nix shell .#nixosConfigurations.dcyclops.pkgs.gnutls -c sh -c 'gnutls-cli --list | grep -ic mlkem'
```
