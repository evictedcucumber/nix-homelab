# Prometheus in a container, scraping the host's cAdvisor for the host's and every container's
# resource use, and itself. Nothing outside the container's network reaches it but Grafana: a
# Caddy in the container serves it over TLS on its own address, and Prometheus itself listens on
# loopback.
{ config, lib, ... }:
let
  domain = config.networking.domain;
  dataDir = "/var/lib/prometheus";
  address = "10.233.0.5";
  port = 9443;
  # The framework names the container's user after the container, and the module's is the same.
  user = "prometheus";
  # The host's cAdvisor front, which only accepts this name.
  cadvisor = config.services.cadvisor;
in
{
  imports = [ ../framework ];

  containers.prometheus = {
    localAddress = address;
    uid = 3003;
    inherit dataDir;
    dataSubdirs = [ "caddy" ];

    config = {
      # Only Grafana, which queries it.
      containerFirewall.allowFrom.grafana = [ port ];
      containerFirewall.hostPorts = [ cadvisor.tlsPort ];

      services.prometheus = {
        enable = true;
        listenAddress = "127.0.0.1";
        # Below /var/lib, where the module keeps it, not the `prometheus2` it defaults to.
        stateDir = user;
        retentionTime = "15d";
        globalConfig.scrape_interval = "15s";
        scrapeConfigs = [
          {
            job_name = "cadvisor";
            scheme = "https";
            tls_config = {
              server_name = cadvisor.tlsServerName;
              # Its certificate is of its own CA, as the proxy's backends' are.
              insecure_skip_verify = true;
            };
            static_configs = [
              { targets = [ "${config.containers.prometheus.hostAddress}:${toString cadvisor.tlsPort}" ]; }
            ];
          }
          {
            job_name = "prometheus";
            static_configs = [ { targets = [ "127.0.0.1:9090" ]; } ];
          }
        ];
      };

      # The module gives its user the uid and gid the framework gives the container's user.
      users.users.${user}.uid = lib.mkForce 1000;
      users.groups.${user}.gid = lib.mkForce 1000;

      tlsFront = {
        enable = true;
        serverName = "prometheus.${domain}";
        inherit port user;
        bindAddress = address;
        upstream = "127.0.0.1:9090";
        dataDir = "${dataDir}/caddy";
        # In case Grafana's datasource connects without sending its serverName.
        defaultSni = "prometheus.${domain}";
      };
    };
  };
}
