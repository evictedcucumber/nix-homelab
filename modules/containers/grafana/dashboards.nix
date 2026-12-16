# One dashboard for the host and one per container, from cAdvisor's metrics.
{ lib, containers }:
let
  datasource = {
    type = "prometheus";
    uid = "prometheus";
  };

  panel =
    {
      id,
      type,
      title,
      x,
      y,
      w ? 12,
      h ? 8,
      exprs,
      unit,
      description ? null,
      extra ? { },
    }:
    lib.recursiveUpdate (
      {
        inherit
          id
          type
          title
          datasource
          ;
        gridPos = {
          inherit
            x
            y
            w
            h
            ;
        };
        targets = lib.imap0 (i: t: {
          inherit datasource;
          refId = lib.elemAt [ "A" "B" "C" ] i;
          inherit (t) expr legendFormat;
        }) exprs;
        fieldConfig = {
          defaults = {
            inherit unit;
          }
          // lib.optionalAttrs (type == "timeseries") { min = 0; };
          overrides = [ ];
        };
        options =
          if type == "stat" then
            {
              colorMode = "none";
              graphMode = "none";
              reduceOptions.calcs = [ "lastNotNull" ];
            }
          else
            {
              legend = {
                displayMode = "table";
                placement = "bottom";
                calcs = [
                  "lastNotNull"
                  "max"
                ];
              };
              tooltip = {
                mode = "multi";
                sort = "desc";
              };
            };
      }
      // lib.optionalAttrs (description != null) { inherit description; }
    ) extra;

  series = expr: legendFormat: { inherit expr legendFormat; };

  dashboard = uid: title: panels: {
    inherit uid title panels;
    tags = [ "homelab" ];
    schemaVersion = 42;
    version = 1;
    editable = false;
    graphTooltip = 1;
    refresh = "30s";
    time = {
      from = "now-6h";
      to = "now";
    };
    timezone = "browser";
    templating.list = [ ];
    annotations.list = [ ];
  };

  # The resource panels both kinds of dashboard share, below a row of stats.
  resources =
    {
      cpu,
      memory,
      received,
      sent,
      read,
      written,
    }:
    [
      (panel {
        id = 3;
        type = "timeseries";
        title = "CPU";
        x = 0;
        y = 5;
        exprs = [ (series cpu "cores used") ];
        unit = "none";
        description = "CPU cores' worth of time in use.";
      })
      (panel {
        id = 4;
        type = "timeseries";
        title = "Memory";
        x = 12;
        y = 5;
        exprs = [ (series memory "working set") ];
        unit = "bytes";
      })
      (panel {
        id = 5;
        type = "timeseries";
        title = "Network received";
        x = 0;
        y = 13;
        exprs = [ (series received "{{interface}}") ];
        unit = "Bps";
      })
      (panel {
        id = 6;
        type = "timeseries";
        title = "Network sent";
        x = 12;
        y = 13;
        exprs = [ (series sent "{{interface}}") ];
        unit = "Bps";
      })
      (panel {
        id = 7;
        type = "timeseries";
        title = "Disk read";
        x = 0;
        y = 21;
        exprs = [ (series read "read") ];
        unit = "Bps";
      })
      (panel {
        id = 8;
        type = "timeseries";
        title = "Disk write";
        x = 12;
        y = 21;
        exprs = [ (series written "written") ];
        unit = "Bps";
      })
    ];

  uptime =
    x: expr:
    panel {
      id = 2;
      type = "stat";
      title = "Uptime";
      inherit x;
      y = 0;
      w = 24 - x;
      h = 5;
      exprs = [ (series expr "") ];
      unit = "s";
    };

  host = dashboard "host" "Host" (
    [
      (panel {
        id = 1;
        type = "stat";
        title = "Scrape targets";
        x = 0;
        y = 0;
        w = 4;
        h = 5;
        exprs = [ (series "min(up)" "") ];
        unit = "none";
        description = "UP when cAdvisor and Prometheus both answer their scrapes.";
        extra = {
          fieldConfig.defaults = {
            mappings = [
              {
                type = "value";
                options = {
                  "0" = {
                    text = "DOWN";
                    color = "red";
                  };
                  "1" = {
                    text = "UP";
                    color = "green";
                  };
                };
              }
            ];
            thresholds = {
              mode = "absolute";
              steps = [
                {
                  color = "red";
                  value = null;
                }
                {
                  color = "green";
                  value = 1;
                }
              ];
            };
          };
          options.colorMode = "background";
        };
      })
      (uptime 4 ''time() - container_start_time_seconds{id="/"}'')
    ]
    ++ resources {
      cpu = ''sum(rate(container_cpu_usage_seconds_total{id="/"}[5m]))'';
      memory = ''container_memory_working_set_bytes{id="/"}'';
      received = ''rate(container_network_receive_bytes_total{id="/", interface!~"ve-.+|lo"}[5m])'';
      sent = ''rate(container_network_transmit_bytes_total{id="/", interface!~"ve-.+|lo"}[5m])'';
      read = ''sum(rate(container_blkio_device_usage_total{id="/", operation="Read"}[5m]))'';
      written = ''sum(rate(container_blkio_device_usage_total{id="/", operation="Write"}[5m]))'';
    }
  );

  container =
    name:
    let
      id = ''id="/machine.slice/container@${name}.service"'';
      # The host's end of the container's veth sends what the container receives.
      veth = ''id="/", interface="ve-${name}"'';
    in
    dashboard "container-${name}" "Container: ${name}" (
      [ (uptime 0 "time() - container_start_time_seconds{${id}}") ]
      ++ resources {
        cpu = "sum(rate(container_cpu_usage_seconds_total{${id}}[5m]))";
        memory = "container_memory_working_set_bytes{${id}}";
        received = "rate(container_network_transmit_bytes_total{${veth}}[5m])";
        sent = "rate(container_network_receive_bytes_total{${veth}}[5m])";
        read = ''sum(rate(container_blkio_device_usage_total{${id}, operation="Read"}[5m]))'';
        written = ''sum(rate(container_blkio_device_usage_total{${id}, operation="Write"}[5m]))'';
      }
    );
in
{
  inherit host;
}
// lib.listToAttrs (map (n: lib.nameValuePair "container-${n}" (container n)) containers)
