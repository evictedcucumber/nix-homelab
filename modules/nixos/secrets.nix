# Secrets encrypted per host in secrets/<host>.yaml. A host decrypts them with its fixed age
# key, which `just secrets-push` installs after each install.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  adminUser = "captain";
  keyFile = config.sops.age.keyFile;
  # Reads one post-quantum age secret key from stdin and never replaces a key: it exits 3 when
  # one exists. It then activates again, so the passwords take effect without a deploy.
  installAgeKey = pkgs.writeShellApplication {
    name = "install-age-key";
    runtimeInputs = [
      pkgs.age
      pkgs.coreutils
    ];
    inheritPath = false;
    text = ''
      key_file=${lib.escapeShellArg keyFile}
      if [ -e "$key_file" ] || [ -L "$key_file" ]; then
        echo "$key_file exists: remove it first to replace the key" >&2
        exit 3
      fi
      key=$(head -c 1024)
      # Split so the pre-commit secrets check does not take it for a key.
      prefix="AGE-SECRET""-KEY-PQ-1"
      if ! [[ $key =~ ^"$prefix"[A-Z0-9]+$ ]] || ! printf '%s\n' "$key" | age-keygen -y > /dev/null; then
        echo "stdin is not exactly one post-quantum age secret key" >&2
        exit 1
      fi
      (
        umask 077
        install -d -m 755 "$(dirname "$key_file")"
        tmp=$(mktemp "$key_file.XXXXXX")
        trap 'rm -f -- "$tmp"' EXIT
        printf '%s\n' "$key" > "$tmp"
        # A hard link fails if the key appeared meanwhile, and shows the key complete or not at all.
        ln -- "$tmp" "$key_file"
      )
      if ! ( umask 022; cd /; /run/current-system/activate < /dev/null ); then
        echo "activation reported errors: the key is installed, and a reboot retries activation" >&2
        exit 1
      fi
    '';
  };
in
{
  sops = {
    defaultSopsFile = ../../secrets/${config.networking.hostName}.yaml;
    age = {
      keyFile = "/var/lib/sops-nix/key.txt";
      sshKeyPaths = [ ];
    };
    gnupg.sshKeyPaths = [ ];
  };

  environment.systemPackages = [ installAgeKey ];
  # No password works on a fresh host, so captain installs the age key without one. "" allows no
  # arguments. Rules later in the file win, so this comes after the wheel rule.
  security.sudo.extraRules = [
    {
      users = [ adminUser ];
      runAs = "root";
      commands = [
        {
          command = ''${installAgeKey}/bin/install-age-key ""'';
          options = [
            "NOPASSWD"
            "NOSETENV"
          ];
        }
      ];
    }
  ];
}
