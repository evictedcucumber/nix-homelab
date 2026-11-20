{ lib, ... }:
{
  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    # A file already in the way would otherwise fail activation, and the deploy with it.
    backupFileExtension = "hm-bak";
    overwriteBackup = true;
    sharedModules = [
      ../../home/common.nix
      # The system generation already keeps each home generation alive.
      { home.activationGenerateGcRoot = false; }
    ];
    users = lib.genAttrs (import ./login-users.nix) (user: ../../home/${user}.nix);
  };
}
