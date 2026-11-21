# Secrets encrypted per host in secrets/<host>.yaml. A host decrypts them with its fixed age
# key, which `just secrets-push` installs after each install.
{ config, ... }:
{
  sops = {
    defaultSopsFile = ../../secrets/${config.networking.hostName}.yaml;
    age = {
      keyFile = "/var/lib/sops-nix/key.txt";
      sshKeyPaths = [ ];
    };
    gnupg.sshKeyPaths = [ ];
  };
}
