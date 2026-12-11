# The nspawn flags the framework adds to a container, built in one place so network.nix can
# check that a container has those and no others.
{
  # Idmapped, so files keep their in-container UIDs on disk. Otherwise nspawn could fall back to
  # chowning the container's files, and the data directory's owner wouldn't be the one it expects.
  ownership = "--private-users-ownership=map";
  bind = name: dataDir: "--bind=${import ./host-dir.nix name}:${dataDir}:owneridmap";
  credential = id: path: "--load-credential=${id}:${path}";
}
