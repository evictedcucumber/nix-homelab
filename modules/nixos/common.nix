{
  config,
  lib,
  pkgs,
  ...
}:
let
  adminUser = "captain";
  loginUsers = import ./login-users.nix;
  passwordSecret = name: "login-password-${name}";
  sopsFile = config.sops.defaultSopsFile;
  # The keys of an encrypted sops file are plaintext.
  missingPasswords = lib.filter (
    name: !lib.hasInfix "\n${passwordSecret name}:" ("\n" + builtins.readFile sopsFile)
  ) loginUsers;
  keyFile = config.sops.age.keyFile;
  # Reads one age secret key from stdin, as its post-quantum format, and never replaces a key.
  # It exits 3 when a key exists. Activating again makes the passwords take effect without a
  # deploy: the login password secrets decrypt before the users are set up.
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
  time.timeZone = "Africa/Johannesburg";
  i18n.defaultLocale = "en_ZA.UTF-8";
  services.xserver.xkb.layout = "za";
  console.useXkbConfig = true;
  networking.timeServers = [ "time.cloudflare.com" ];
  services.chrony = {
    enable = true;
    enableNTS = true;
    # rtcsync can't be used alongside this.
    enableRTCTrimming = false;
    makestep.threshold = 1.0;
    extraConfig = "rtcsync";
  };

  nix = {
    settings = {
      experimental-features = [
        "nix-command"
        "flakes"
      ];
      auto-optimise-store = true;
      # Only root is trusted, so a deploy must arrive signed with a key in keys/.
      trusted-users = [ "root" ];
      # Containers get the daemon socket, so only the host's own users may use it.
      allowed-users = [
        "root"
      ]
      ++ loginUsers;
      require-sigs = true;
      trusted-public-keys = [
        "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
        (lib.trim (builtins.readFile ../../keys/nix-homelab-signing.pub))
        (lib.trim (builtins.readFile ../../keys/nix-homelab-signing-backup.pub))
      ];
      # Hosts never build. The control node builds everything, and deploys push it here.
      max-jobs = 0;
    };
    gc = {
      automatic = true;
      dates = "weekly";
      options = "--delete-older-than 30d";
    };
  };

  # Each generation keeps a kernel and initrd on the small ESP.
  boot.loader.systemd-boot.configurationLimit = lib.mkDefault 10;

  networking.domain = "homelab.zezura.cc";

  services.openssh = {
    enable = true;
    # Only keys set in this repo count, not ones added to ~/.ssh on the host.
    authorizedKeysInHomedir = false;
    hostKeys = [
      {
        type = "mldsa44-ed25519";
        path = "/etc/ssh/ssh_host_mldsa44_ed25519_key";
      }
    ];
    settings = {
      AuthenticationMethods = "publickey";
      # Post-quantum hybrids only.
      KexAlgorithms = [
        "mlkem768x25519-sha256"
        "sntrup761x25519-sha512"
      ];
      Ciphers = [
        "aes256-gcm@openssh.com"
        "chacha20-poly1305@openssh.com"
      ];
      Macs = [ "hmac-sha2-512-etm@openssh.com" ];
      HostKeyAlgorithms = "ssh-mldsa44-ed25519";
      PubkeyAcceptedAlgorithms = "ssh-mldsa44-ed25519";
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "no";
      AllowUsers = [ adminUser ];
      MaxAuthTries = 3;
      LoginGraceTime = 30;
      AllowTcpForwarding = false;
      AllowAgentForwarding = false;
      AllowStreamLocalForwarding = false;
      PermitTunnel = false;
      LogLevel = "VERBOSE";
      ClientAliveInterval = 600;
      ClientAliveCountMax = 1;
      Banner = "${pkgs.writeText "ssh-banner" "Authorized use only. Activity on this system is logged.\n"}";
    };
  };

  users.users.${adminUser} = {
    isNormalUser = true;
    uid = 1000;
    group = adminUser;
    extraGroups = [ "wheel" ];
    hashedPasswordFile = config.sops.secrets.${passwordSecret adminUser}.path;
    openssh.authorizedKeys.keys = [
      "ssh-mldsa44-ed25519 AAAAE3NzaC1tbGRzYTQ0LWVkMjU1MTkAAAVAsXEl0G1u0FfH0rLF8lajqkupKlZR5p2Jk0bsof6QbgHafX+i9dJQoTvzqpNYc5fM4jKvU1K8esT+3//r72SVXtTxuFrpxn1yJMnmNXcf1oqcHZlhdvmS8sb/SIUEJ166KduTmAnLVDpkJK0X4GQ0HVOWpz5Psz5p28ZSFdZdHPDhMotaVWIsDywKplJ8umzgY3QXyqkf+GLgT+5KK288Vl+bv5q9rGYgfST8/XgOy458dAr9261G1WbC+3D+rwzsGpUNWg1BSSxz9rcMZnsxmpfCfGxjsA+elOduEp+SWR74WxxMPcSeP0YZGBXqEQ3oewwmSfcYJgYFaD+NSvOLWMkgWJrnMBuUt9JljLJGaJIsEFn9fuAisFkWLuqpkuEkbfFrV1A8bRUfZ4Mj8upz6NuLyrA64ddrwdiGNBd9hoAwdgsmaQ14+8p/gx/+42ZDVbLWzRtFbZ9fLE2cH4BMbKnBorhjGFGt7Gv8VxLvbPUr4NRr89mWjGgx4w2fzYMFKvUO/Aqm0Bk+31n7Ac2aHyPmsDJoAn8ElmLyu7Z5QpBD5DC/nilfkaqwVahfWFonEzGSTUo0n3mr9yv9DLSv/oai9dalv6q/4zi/6M6WdydD3keZ5XEyvZxY39h2Sf6LS5ZFDdTzNcGOtI/o6MXWR3YaL4Qex+r0lX+JE4NeAH2OUwC/zEIsG2dNR9FbIhNFn9xWcOFonwa89YEqE1RS87NHSZYSBVz4mC+z+ylXXPi2FTrzgVXzI66SI3MZdU1zan4L+8NlKcCrFCHf/QwalrsSfSSy6zmImZBOtCX6MH+jcdaFWTZOsZRN9KX/cPFM1HhsHip3S86jJvDz1NvMqyRPvrEQAFF3gv8TLcZzst877NZuU4Bg7Qk+h/dzln9JsFDCJKOmTnzUjP3iFEWEhYmA0xg7u2YceHJoeCPlx66eXOYmaqU5BVykZWCmiOeMMmjlhHgiFSi8fa2mvypit+MT/4w175B1bKmKGQtotK3HBXb15LvjVW3B4YxzMWWdRxVr96gmWUXCia5wCEkaZM8DFIQCgprqERiZHI39ClBs2rqQY3kdx1VFXbmIf2ZUraiaOK7BlQelyRT74YrOSHnsrzjJDCmEqC7BBQ2gyuxTzuumNW2/kXS+MuYiJ8I29DBI6hCLpevHyhpK8cHk3jF4ffWwPHL38ejRMPdm/TtZfkVbuhnGuxrsmnN9mc0OxNNdd8K7ddApR/Vq5ZlhzYpAjrVsDJyz3qVNZaCwI6f0r2yd6cqrrKF/N7rWNldcI9XZ+JQYiEbsU+m6/AMqH/RE9YaxhzrTDK/OhcwuMnPODiGP19Nd//Pk7/AF+Uq/qScfWBZDlJgoGO1KzBVyNWnsj403IG1sPGEJ38JlErPmFl2HgJFnxzmJa78EQq2y2p6vhIDt9G4zifleUkSyW+GMUHH2Zwjml4fenKRhCIMnbtLXHWsX5QVH1oA4bf7OXo//IBLDJkQBBnpv0P6yIK2Qc6vDYXt9D97cnxSZ+6psph+duFyJoERKzhRMscBTCLSeYT8lvLTpPMKiMMMfyzNewmHkfjhm4VUjUZP8VVtubtyhU5tNu+BGyviBZtdNmEs4zNHmFbwKO4JkNqxQHMsWmvlXZUoqNZWvjdYSu09hLd6XJQ531qYHKRB7cbGSGLbDVIYTtXHpbIFHV9GoX6Y79zo/S947If/im22muQq/Ato8JLIzildZEW7snhrIlsHftsPEvyvjyMHsu5WmEmrsVSuTLnvF1sKc26EPVepRgXrdxpWJJ/y7aqj6GWK3 nix-homelab-control-node"
    ];
  };

  users.users.riley = {
    isNormalUser = true;
    uid = 2000;
    group = "riley";
    hashedPasswordFile = config.sops.secrets.${passwordSecret "riley"}.path;
  };

  users.groups = {
    ${adminUser}.gid = 1000;
    riley.gid = 2000;
  };

  # Decrypted before the users are set up. A fresh host has no age key, so no passwords, until
  # `just secrets-push` installs it.
  sops.secrets = lib.genAttrs (map passwordSecret loginUsers) (_: {
    neededForUsers = true;
  });

  environment.systemPackages = [ installAgeKey ];
  # captain installs the age key once on a fresh host, before any password works. "" allows no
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

  users.mutableUsers = false;
  # NixOS needs a root account, so lock it.
  users.users.root.hashedPassword = "!";

  assertions = [
    {
      assertion = missingPasswords == [ ];
      message = "secrets/${config.networking.hostName}.yaml has no login password for: ${lib.concatStringsSep ", " missingPasswords}. Run ${
        lib.concatMapStringsSep ", " (
          name: "'just set-password ${config.networking.hostName} ${name}'"
        ) missingPasswords
      }.";
    }
    {
      assertion = config.users.users.${adminUser}.openssh.authorizedKeys.keys != [ ];
      message = "Add an SSH public key for ${adminUser} in modules/nixos/common.nix: password and root SSH logins are disabled, so deploying without one locks you out.";
    }
    {
      assertion =
        lib.all (lib.hasPrefix "ssh-mldsa44-ed25519 ")
          config.users.users.${adminUser}.openssh.authorizedKeys.keys;
      message = "${adminUser}'s SSH keys in modules/nixos/common.nix must be ssh-mldsa44-ed25519: sshd accepts no other type.";
    }
  ];
}
