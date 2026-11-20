{
  description = "NixOS homelab managed with a Nix flake";

  inputs = {
    # Custom packages and overrides on top of nixos-unstable, with its own nixpkgs and
    # home-manager pins.
    my-nixpkgs.url = "github:evictedcucumber/nixpkgs";
    nixpkgs.follows = "my-nixpkgs/nixpkgs";
    home-manager.follows = "my-nixpkgs/home-manager";

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      my-nixpkgs,
      nixpkgs,
      disko,
      home-manager,
      treefmt-nix,
      sops-nix,
    }:
    let
      vmHosts = [
        "dcyclops"
        "tcyclops"
      ];

      hostModules = name: [
        {
          networking.hostName = name;
          nixpkgs.overlays = [
            my-nixpkgs.overlays.default
            # Fallback for packages broken on unstable, used as `pkgs.stable.<name>`.
            my-nixpkgs.overlays.stable
          ];
        }
        disko.nixosModules.disko
        home-manager.nixosModules.home-manager
        sops-nix.nixosModules.sops
        ./modules/nixos
        ./modules/containers
        ./hosts/${name}/configuration.nix
      ];

      mkHost =
        name:
        nixpkgs.lib.nixosSystem {
          modules = hostModules name;
        };

      # The servers with throwaway login hashes, so tests don't need users/*.hash.
      testHosts = nixpkgs.lib.genAttrs vmHosts (
        name: self.nixosConfigurations.${name}.extendModules { modules = [ ./tests/secrets/users.nix ]; }
      );

      # Not a managed server, so it leaves out the modules every host shares.
      vmDev = nixpkgs.lib.nixosSystem {
        specialArgs.dcyclops = self.nixosConfigurations.dcyclops.config;
        modules = [
          { networking.hostName = "dev"; }
          disko.nixosModules.disko
          ./hosts/dev/configuration.nix
        ];
      };

      mkInstallerIso =
        hosts: name:
        let
          installer = nixpkgs.lib.nixosSystem {
            modules = [
              "${nixpkgs}/nixos/modules/installer/cd-dvd/installation-cd-minimal.nix"
              (import ./modules/nixos/auto-installer.nix { target = hosts.${name}; })
            ];
          };
        in
        {
          name = "${name}-iso";
          value = installer.config.system.build.isoImage;
        };

      forAllSystems =
        f:
        nixpkgs.lib.genAttrs [ "x86_64-linux" ] (
          system:
          let
            pkgs = nixpkgs.legacyPackages.${system};
          in
          f {
            inherit pkgs;
            treefmt = treefmt-nix.lib.evalModule pkgs ./treefmt.nix;
          }
        );
    in
    {
      nixosConfigurations = nixpkgs.lib.genAttrs vmHosts mkHost // {
        dev = vmDev;
      };

      packages.x86_64-linux = builtins.listToAttrs (
        map (mkInstallerIso self.nixosConfigurations) (vmHosts ++ [ "dev" ])
      );

      # Not checks, because `nix flake check` would then need uid-range. `just test` runs these.
      legacyPackages.x86_64-linux = {
        tests = import ./tests {
          inherit hostModules sops-nix;
          pkgs = nixpkgs.legacyPackages.x86_64-linux;
        };
        testHosts = builtins.mapAttrs (_: host: host.config.system.build.toplevel) testHosts;
        # The installers of the test hosts, which build without the real login hashes.
        testIsos = builtins.listToAttrs (
          map (mkInstallerIso (testHosts // { dev = vmDev; })) (vmHosts ++ [ "dev" ])
        );
      };

      formatter = forAllSystems ({ treefmt, ... }: treefmt.config.build.wrapper);

      checks =
        nixpkgs.lib.recursiveUpdate
          (forAllSystems (
            { treefmt, ... }:
            {
              formatting = treefmt.config.build.check self;
            }
          ))
          {
            x86_64-linux.eval = import ./tests/eval {
              inherit (nixpkgs) lib;
              pkgs = nixpkgs.legacyPackages.x86_64-linux;
              hosts = testHosts;
            };
          };

      devShells = forAllSystems (
        { pkgs, treefmt }:
        {
          default = pkgs.mkShellNoCC {
            packages = [
              pkgs.age
              pkgs.just
              pkgs.lefthook
              pkgs.mkpasswd
              pkgs.nixd
              pkgs.nixos-rebuild
              pkgs.sops
              pkgs.ssh-to-age
              pkgs.vulnix
              pkgs.yq-go
              treefmt.config.build.wrapper
            ];
            shellHook = "lefthook install > /dev/null";
          };
        }
      );
    };
}
