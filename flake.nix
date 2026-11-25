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
          # For containers, whose modules the host can't import for them.
          _module.args.my-nixpkgs = my-nixpkgs;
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

      formatter = forAllSystems ({ treefmt, ... }: treefmt.config.build.wrapper);

      checks = forAllSystems (
        { treefmt, ... }:
        {
          formatting = treefmt.config.build.check self;
        }
      );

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
