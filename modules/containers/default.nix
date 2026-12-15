# Every container the hosts run. Each sets its uid, and lan.hostNumber if the LAN reaches it.
{
  imports = [
    ./certificate.nix
    ./pocket-id
    ./proxy
    ./technitium
  ];
}
