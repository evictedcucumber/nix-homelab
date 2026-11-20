# The host's container-guard, with each container's own egress firewall opened so it's what's tested.
let
  container = localAddress: uid: extra: {
    inherit localAddress uid;
    config =
      { pkgs, ... }:
      {
        imports = [ extra ];
        containerFirewall.extraOutputRules = "accept";
        environment.systemPackages = [ pkgs.curl ];
        networking.firewall.allowedTCPPorts = [ 80 ];
        services.nginx = {
          enable = true;
          virtualHosts.default.locations."/".return = "200 ok";
        };
      };
  };
in
{
  name = "container-isolation";

  containers.machine =
    { pkgs, ... }:
    {
      imports = [ ./host.nix ];
      containers = {
        a = container "10.233.0.10" 3001 { };
        # Lets a in on port 80, and also listens on 81, which nothing opens to a.
        b = container "10.233.0.11" 3002 {
          containerFirewall.allowFrom.a = [ 80 ];
          networking.firewall.allowedTCPPorts = [ 81 ];
          services.nginx.virtualHosts.second = {
            listen = [
              {
                addr = "0.0.0.0";
                port = 81;
              }
            ];
            locations."/".return = "200 ok";
          };
        };
        c = container "10.233.0.12" 3003 { };
        d = container "10.233.0.13" 3004 { containerFirewall.allowDns = true; };
      };
      services.openssh.enable = true;
      environment.systemPackages = [ pkgs.dig ];
      # Something listens on port 53 of the container link, so only the guard keeps a out.
      services.dnsmasq = {
        enable = true;
        resolveLocalQueries = false;
        settings = {
          listen-address = "10.233.0.1";
          bind-dynamic = true;
          no-resolv = true;
          log-queries = true;
          address = "/probe.test/192.0.2.1";
        };
      };
    };

  testScript = ''
    start_all()
    machine.wait_for_unit("container@a.service")
    machine.wait_for_unit("container@b.service")
    machine.wait_for_unit("container@c.service")
    machine.wait_for_unit("container@d.service")

    # Proves the network is up, so the drops below come from the firewalls.
    machine.wait_until_succeeds("curl -sf --max-time 2 http://10.233.0.10/")
    machine.wait_until_succeeds("curl -sf --max-time 2 http://10.233.0.11/")
    machine.wait_until_succeeds("curl -sf --max-time 2 http://10.233.0.12/")
    machine.wait_until_succeeds("curl -sf --max-time 2 http://10.233.0.13/")
    machine.wait_until_succeeds("dig +short @10.233.0.1 probe.test | grep -x 192.0.2.1")
    machine.wait_for_open_port(22)

    def leader_of(container):
        return machine.succeed(f"machinectl show {container} --property=Leader --value").strip()

    # nixos-container run can't enter a container's other namespaces in the sandbox.
    def connect_from(container, address, port):
        status, _ = machine.execute(
            f"nsenter --target {leader_of(container)} --net timeout 3 bash -c '</dev/tcp/{address}/{port}'"
        )
        return status

    def dig_from(container, *args):
        return machine.execute(
            f"nsenter --target {leader_of(container)} --net dig +short +time=2 +tries=1 {' '.join(args)}"
        )

    # The host has no nginx, so this only connects from inside a.
    with subtest("connections from a's network namespace work"):
        machine.wait_until_succeeds(f"nsenter --target {leader_of('a')} --net curl -sf --max-time 2 http://127.0.0.1/")

    # 124 is timeout's status: dropped, rather than refused or failing for another reason.
    with subtest("containers can't reach each other"):
        assert connect_from("a", "10.233.0.12", 80) == 124
        assert connect_from("c", "10.233.0.10", 80) == 124

    with subtest("a container can reach another only on the ports it allowed it"):
        assert connect_from("a", "10.233.0.11", 80) == 0
        assert connect_from("a", "10.233.0.11", 81) == 124

    with subtest("allowing one container doesn't allow the others, or the reverse"):
        assert connect_from("c", "10.233.0.11", 80) == 124
        assert connect_from("b", "10.233.0.10", 80) == 124

    with subtest("containers can't reach the host's SSH"):
        assert connect_from("a", "10.233.0.1", 22) == 124

    with subtest("containers can't reach the host's other addresses"):
        machine.succeed("ip addr add 192.0.2.2/32 dev lo")
        # Control: the firewall accepts SSH on every address, so only the guard stops a.
        machine.succeed("timeout 3 bash -c '</dev/tcp/192.0.2.2/22'")
        assert connect_from("a", "192.0.2.2", 22) == 124

    with subtest("containers can't reach DNS unless they asked for it"):
        assert connect_from("a", "10.233.0.1", 53) == 124
        assert connect_from("d", "10.233.0.1", 53) == 0
        assert dig_from("a", "@10.233.0.1", "probe.test")[0] != 0
        assert dig_from("d", "@10.233.0.1", "probe.test") == (0, "192.0.2.1\n")

    with subtest("a container can't send DNS queries with another container's address"):
        machine.succeed("nsenter --target " + leader_of("d") + " --net ip addr add 10.233.0.10/32 dev lo")
        # The reply would go to a, so what matters is whether the query got through.
        dig_from("d", "-b", "10.233.0.10", "@10.233.0.1", "forged.test")
        dig_from("d", "@10.233.0.1", "own.test")
        # dnsmasq logs queries in order, so once the later one is logged the forged one would be too.
        machine.wait_until_succeeds("journalctl -u dnsmasq | grep -F 'own.test from 10.233.0.13'")
        machine.fail("journalctl -u dnsmasq | grep -F 'forged.test from 10.233.0.10'")
  '';
}
