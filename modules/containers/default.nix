# Every container the hosts run. Each sets its uid and lan.hostNumber, and a host's lan.prefix
# makes it an address.
{
  imports = [
    ./certificate.nix
    ./proxy
    ./technitium
  ];
}
