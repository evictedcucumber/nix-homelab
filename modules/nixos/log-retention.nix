# Log limits for hosts and containers.
{ lib, ... }:
{
  # The minimal profile turns it off, which leaves nixpkgs' wtmp and btmp rules unused.
  services.logrotate.enable = true;

  services.journald.settings.Journal = {
    SystemMaxUse = lib.mkDefault "2G";
    # Retention only removes archived files, so archive sooner than the default month.
    MaxFileSec = "1week";
    MaxRetentionSec = "1month";
  };
}
