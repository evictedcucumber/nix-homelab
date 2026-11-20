let
  address = "10.233.0.2";
  # What the server reports: it adds the port of the protocol to the name.
  forwarder = ip: "one.one.one.one:853 (${ip})";
in
{
  name = "technitium";

  containers.machine =
    { pkgs, ... }:
    {
      imports = [
        ./host.nix
        ../../modules/containers/technitium
      ];
      environment.systemPackages = [
        pkgs.dig
        pkgs.jq
      ];
    };

  # There's no upstream in the sandbox, so this doesn't cover lookups.
  testScript = ''
    import json
    import shlex

    start_all()
    machine.wait_for_unit("container@technitium.service")

    api = "https://${address}/api"

    def post(path, params):
        data = " ".join(f"--data-urlencode {shlex.quote(f'{k}={v}')}" for k, v in params.items())
        return json.loads(machine.succeed(f"curl -sk --max-time 10 {data} {api}/{path}"))

    def login(password):
        return post("user/login", {"user": "admin", "pass": password})

    def wait_for_api():
        machine.wait_until_succeeds("curl -skf --max-time 5 https://${address}/ -o /dev/null", timeout=180)

    def wait_for_settings():
        show = "systemctl --machine=technitium show --value -p"
        unit = "technitium-dns-server-settings.service"
        machine.wait_until_succeeds(f"test $({show} SubState {unit}) = exited", timeout=180)
        assert machine.succeed(f"{show} Result {unit}").strip() == "success"

    # The password sops decrypted on the host, which the container got as a credential.
    password = machine.succeed("cat /run/secrets/technitium-admin-password")
    assert password

    with subtest("the web interface answers over HTTPS and port 80 redirects to it"):
        wait_for_api()
        wait_for_settings()
        redirect = machine.succeed("curl -s --max-time 5 -o /dev/null -w '%{http_code} %{redirect_url}' http://${address}/")
        code, target = (redirect.split() + [""])[:2]
        assert code in ("301", "302", "307", "308"), redirect
        assert target.startswith("https://"), redirect

    with subtest("the API is not served over plain HTTP"):
        redirect = machine.succeed("curl -s --max-time 5 -o /dev/null -w '%{http_code} %{redirect_url}' -d user=admin -d pass=x http://${address}/api/user/login")
        code, target = (redirect.split() + [""])[:2]
        assert code in ("301", "302", "307", "308"), redirect
        assert target.startswith("https://"), redirect

    with subtest("the DNS server answers on port 53, over UDP and TCP"):
        # A refusal or failure still shows it answers, as there is no upstream here.
        for mode in ["", "+tcp"]:
            out = machine.succeed(f"dig {mode} +time=3 +tries=1 @${address} example.com")
            assert "status:" in out, out

    with subtest("the server answers for a record added through the API"):
        token = login(password)["token"]
        def call(path, **params):
            query = "&".join(f"{k}={v}" for k, v in {"token": token, **params}.items())
            reply = json.loads(machine.succeed(f"curl -sk --max-time 10 '{api}/{path}?{query}'"))
            assert reply["status"] == "ok", reply
        call("zones/create", zone="test.internal", type="Primary")
        call("zones/records/add", domain="host.test.internal", zone="test.internal", type="A", ipAddress="192.0.2.10", ttl="60")
        for mode in ["", "+tcp"]:
            out = machine.succeed(f"dig {mode} +time=3 +tries=1 @${address} host.test.internal A")
            assert "status: NOERROR" in out, out
            assert machine.succeed(f"dig {mode} +short +time=3 +tries=1 @${address} host.test.internal A").strip() == "192.0.2.10"
        assert "status: NXDOMAIN" in machine.succeed("dig +time=3 +tries=1 @${address} missing.test.internal A")

    with subtest("only Cloudflare over TLS is allowed out, by the host and the container"):
        pattern = r"ip daddr \{ 1\.0\.0\.1, 1\.1\.1\.1 \} tcp dport 853 accept"
        machine.succeed(f"nft list ruleset | grep -E {shlex.quote('iifname \"ve-technitium\" ' + pattern)}")
        machine.succeed(f"systemd-run -M technitium --pipe -q /run/current-system/sw/bin/nft list ruleset | grep -E {shlex.quote(pattern)}")

    with subtest("no other DNS listener is open"):
        machine.fail("curl -sk --max-time 3 http://${address}:5380")
        machine.fail("curl -sk --max-time 3 https://${address}:53443")
        machine.fail("curl -sk --max-time 3 https://${address}:853")
        machine.fail("curl -sk --max-time 3 http://${address}:8053")

    # The sandbox can't give the container a user namespace, so the owneridmap bind isn't made here
    # and the server's data stays under the container's root, which only the in-container UID shows.
    with subtest("the host and container users own their directories"):
        owner = machine.succeed("stat -c %u:%g:%a /var/lib/container-data/technitium").strip()
        assert owner == "3000:3000:700", owner
        assert machine.succeed("stat -c %u:%g:%a /var/lib/container-data").strip() == "0:0:700"
        root = "/var/lib/nixos-containers/technitium"
        state = machine.succeed(f"stat -c %u:%g:%a {root}/var/lib/technitium-dns-server").strip()
        assert state == "1000:1000:700", state
        machine.wait_until_succeeds(f"test -e {root}/var/lib/technitium-dns-server/dns.config", timeout=60)
        assert machine.succeed(f"stat -c %u:%g {root}/var/lib/technitium-dns-server/dns.config").strip() == "1000:1000"
        assert set(machine.succeed("ps -o uid= -C DnsServerApp").split()) == {"1000"}

    with subtest("the login accepts the password from the secrets file"):
        reply = login(password)
        assert reply["status"] == "ok", reply

    with subtest("the login rejects other passwords"):
        assert login(password + "x")["status"] == "error"
        assert login("admin")["status"] == "error"
        assert login("")["status"] == "error"

    def settings():
        token = login(password)["token"]
        reply = machine.succeed(f"curl -sk --max-time 10 -H 'Authorization: Bearer {token}' {api}/settings/get")
        return json.loads(reply)["response"]

    with subtest("the settings are the ones Nix sets"):
        wait_for_settings()
        s = settings()
        assert s["forwarders"] == ["${forwarder "1.1.1.1"}", "${forwarder "1.0.0.1"}"], s["forwarders"]
        assert s["forwarderProtocol"] == "Tls"
        assert s["dnssecValidation"] is True
        assert s["enableBlocking"] is False
        assert s["recursion"] == "AllowOnlyForPrivateNetworks"
        assert s["loggingType"] == "Console"
        assert s["dnsServerEnableCheckForUpdate"] is False
        assert (s["webServiceHttpPort"], s["webServiceTlsPort"]) == (80, 443)
        assert s["webServiceEnableTls"] and s["webServiceHttpToTlsRedirect"]
        assert not any(s[k] for k in ["enableDnsOverTls", "enableDnsOverHttp", "enableDnsOverHttps", "enableDnsOverHttp3", "enableDnsOverQuic"])

    with subtest("the settings are applied again after the server restarts on its own"):
        token = login(password)["token"]
        machine.succeed(f"curl -sk --max-time 10 -H 'Authorization: Bearer {token}' -d enableBlocking=true {api}/settings/set")
        assert settings()["enableBlocking"] is True
        show = "systemctl --machine=technitium show --value -p InvocationID technitium-dns-server-settings.service"
        before = machine.succeed(show).strip()
        machine.succeed("systemctl --machine=technitium kill --signal=KILL technitium-dns-server.service")
        machine.wait_until_succeeds(f"test \"$({show})\" != {before}", timeout=120)
        wait_for_settings()
        assert settings()["enableBlocking"] is False

    secret = "$(readlink -f /run/secrets/technitium-admin-password)"

    # The server keeps the password it was first started with, and the settings unit says so.
    with subtest("a changed secret fails the settings unit and leaves the password alone"):
        machine.succeed("systemctl stop container@technitium.service")
        machine.succeed(f"printf %s changed-password > {secret}")
        machine.succeed("systemctl start container@technitium.service")
        wait_for_api()
        assert login(password)["status"] == "ok"
        assert login("changed-password")["status"] == "error"
        machine.wait_until_succeeds("systemctl --machine=technitium is-failed technitium-dns-server-settings.service", timeout=60)

    # The server must not run on its fallback password, which is what an empty credential would give it.
    with subtest("an empty secret keeps the server from starting"):
        machine.succeed("systemctl stop container@technitium.service")
        machine.succeed(f": > {secret}")
        machine.succeed("systemctl start container@technitium.service")
        machine.wait_for_unit("container@technitium.service")
        for _ in range(10):
            machine.fail("curl -sk --max-time 3 https://${address}/")
            machine.fail("dig +time=1 +tries=1 @${address} example.com")
            machine.sleep(2)
        machine.succeed(f"printf %s {shlex.quote(password)} > {secret}")
        machine.succeed("systemctl restart container@technitium.service")
        wait_for_api()
        assert login(password)["status"] == "ok"
  '';
}
