# The firewall's SSH rate limit: a source that opens too many connections is dropped, and
# other sources are not.
let
  attempts = 60;
  # Prints one digit per connection: 1 if it was accepted, 0 if it timed out.
  client =
    { pkgs, ... }:
    {
      environment.systemPackages = [ pkgs.python3 ];
      environment.etc."probe.py".text = ''
        import socket
        import sys

        def connect():
            try:
                socket.create_connection(("server", 22), timeout=0.2).close()
                return "1"
            except OSError:
                return "0"

        print("".join(connect() for _ in range(int(sys.argv[1]))))
      '';
    };
in
{
  name = "ssh-limit";

  nodes = {
    server = {
      imports = [ ../modules/nixos/firewall.nix ];
      services.openssh.enable = true;
    };
    client1 = client;
    client2 = client;
  };

  testScript = ''
    start_all()
    server.wait_for_unit("sshd.service")
    server.wait_for_unit("nftables.service")

    def probe(machine, count):
        return machine.succeed(f"python3 /etc/probe.py {count}").strip()

    with subtest("a source opening many connections is cut off"):
        result = probe(client1, ${toString attempts})
        assert len(result) == ${toString attempts}, result
        # The limit is 30 a minute with a burst of 5, so only a few get through.
        assert result[:5] == "1" * 5, result
        assert result.count("1") <= 15, result
        assert result[-10:].count("0") >= 7, result

    with subtest("another source still connects"):
        assert probe(client2, 1) == "1"
  '';
}
