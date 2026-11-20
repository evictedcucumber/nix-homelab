# A container exposed on the host's LAN address, reached from another machine on the LAN.
let
  hostLan = "192.168.1.10";
  exposed = "192.168.1.20";
  # Not private, and not on the LAN's subnet.
  publicSource = "198.51.100.1";
in
{
  name = "lan";

  nodes.host =
    { pkgs, ... }:
    {
      imports = [ ./host.nix ];
      lan = {
        prefix = "192.168.1";
        hostNumber = 10;
        interface = "eth1";
      };
      containers.web = {
        localAddress = "10.233.0.10";
        uid = 3001;
        lan = {
          hostNumber = 20;
          ports = [ { port = 8080; } ];
        };
        config =
          { pkgs, ... }:
          {
            # Only 8080 is exposed, but 8081 is open in the container too.
            networking.firewall.allowedTCPPorts = [
              8080
              8081
            ];
            containerFirewall.extraOutputRules = "accept";
            environment.systemPackages = [ pkgs.curl ];
            systemd.services = builtins.listToAttrs (
              map
                (port: {
                  name = "http-${toString port}";
                  value = {
                    wantedBy = [ "multi-user.target" ];
                    serviceConfig.ExecStart = "${pkgs.python3}/bin/python -m http.server ${toString port}";
                  };
                })
                [
                  8080
                  8081
                ]
            );
          };
      };
      services.openssh.enable = true;
      # The firewall accepts these on every address, so only the input drop stops them.
      networking.firewall.allowedTCPPorts = [ 9000 ];
      systemd.services.host-http = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig.ExecStart = "${pkgs.python3}/bin/python -m http.server 9000";
      };
    };

  nodes.client =
    { pkgs, ... }:
    {
      environment.systemPackages = [ pkgs.curl ];
      networking.firewall.allowedTCPPorts = [ 9000 ];
      systemd.services.client-http = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig.ExecStart = "${pkgs.python3}/bin/python -m http.server 9000";
      };
    };

  testScript = ''
    start_all()
    host.wait_for_unit("container@web.service")
    host.wait_for_open_port(22)
    client.wait_for_unit("client-http.service")

    def reaches(address, port, source=None):
        bind = f"--interface {source}" if source else ""
        status, _ = client.execute(f"curl -sf --max-time 3 {bind} http://{address}:{port}/ -o /dev/null")
        return status == 0

    # Proves the LAN works, so the failures below are drops.
    client.wait_until_succeeds("curl -sf --max-time 3 http://${hostLan}:9000/ -o /dev/null")

    with subtest("the LAN reaches the container's exposed port on its own address"):
        client.wait_until_succeeds("curl -sf --max-time 3 http://${exposed}:8080/ -o /dev/null")

    with subtest("the container's address doesn't expose anything else"):
        assert not reaches("${exposed}", 8081)

    with subtest("the container's address doesn't expose the host's services"):
        assert not reaches("${exposed}", 22)
        assert not reaches("${exposed}", 9000)
        client.succeed("curl -sf --max-time 3 http://${hostLan}:9000/ -o /dev/null")

    with subtest("sources outside the private ranges are refused"):
        client.succeed("ip addr add ${publicSource}/32 dev eth1")
        assert reaches("${exposed}", 8080, "192.168.1.1")
        assert not reaches("${exposed}", 8080, "${publicSource}")

    with subtest("the container can't reach the LAN"):
        status, _ = host.execute(
            "nsenter --target $(machinectl show web --property=Leader --value) --net "
            "timeout 3 bash -c '</dev/tcp/192.168.1.1/9000'"
        )
        assert status == 124
  '';
}
