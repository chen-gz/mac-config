{
  description = "Cross-platform NixOS, nix-darwin, and Home Manager configuration";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixpkgs-unstable";
    nixpkgs-nixos.url = "github:nixos/nixpkgs/nixos-25.11";
    nix-darwin.url = "github:nix-darwin/nix-darwin";
    nix-darwin.inputs.nixpkgs.follows = "nixpkgs";
    home-manager.url = "github:nix-community/home-manager";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";
    home-manager-nixos.url = "github:nix-community/home-manager/release-25.11";
    home-manager-nixos.inputs.nixpkgs.follows = "nixpkgs-nixos";
    nix-homebrew.url = "github:zhaofengli/nix-homebrew";
  };

  outputs =
    inputs@{
      self,
      nix-darwin,
      nixpkgs,
      nixpkgs-nixos,
      home-manager,
      home-manager-nixos,
      nix-homebrew,
      ...
    }:
    let
      # Systems to support
      supportedSystems = [
        "aarch64-darwin"
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = nixpkgs.lib.genAttrs supportedSystems;
      hmLib = nixpkgs.lib.extend (
        l: _: {
          hm = home-manager.lib.hm;
        }
      );
      hmNixosLib = nixpkgs-nixos.lib.extend (
        l: _: {
          hm = home-manager-nixos.lib.hm;
        }
      );
    in
    {
      # 配置格式化工具
      formatter = forAllSystems (system: nixpkgs.legacyPackages.${system}.nixfmt-tree);

      darwinConfigurations = {
        "gg-mac-mini" = nix-darwin.lib.darwinSystem {
          system = "aarch64-darwin";
          specialArgs = {
            inherit inputs;
            username = "guangzong";
            hostname = "gg-mac-mini";
            lib = hmLib;
          };
          modules = [
            ./modules/darwin.nix
            ./modules/media.nix
            ./guangzong.nix
          ];
        };

        "gg-mac-air" = nix-darwin.lib.darwinSystem {
          system = "aarch64-darwin";
          specialArgs = {
            inherit inputs;
            username = "guangzong";
            hostname = "gg-mac-air";
            lib = hmLib;
          };
          modules = [
            ./modules/darwin.nix
            ./guangzong.nix
          ];
        };
      };

      nixosConfigurations = {
        "nixos" = nixpkgs-nixos.lib.nixosSystem {
          system = "x86_64-linux";
          specialArgs = {
            inherit inputs;
            username = "guangzong";
            hostname = "nixos";
          };
          modules = [
            ./hosts/nixos/configuration.nix
            home-manager-nixos.nixosModules.home-manager
            {
              home-manager = {
                useGlobalPkgs = true;
                useUserPackages = true;
                backupFileExtension = "backup";
                extraSpecialArgs = {
                  inherit inputs;
                  hostname = "nixos";
                  lib = hmNixosLib;
                  pkgs-unstable = import nixpkgs {
                    system = "x86_64-linux";
                    config.allowUnfree = true;
                  };
                };
                users.guangzong = {
                  imports = [ ./modules/users/guangzong.nix ];
                };
              };
            }
          ];
        };
      };

      homeConfigurations = {
        "gg-linux" =
          let
            system =
              if builtins.hasAttr builtins.currentSystem nixpkgs.legacyPackages then
                builtins.currentSystem
              else
                "x86_64-linux";
            pkgs = import nixpkgs {
              inherit system;
              config.allowUnfree = true;
            };
          in
          home-manager.lib.homeManagerConfiguration {
            inherit pkgs;
            extraSpecialArgs = {
              inherit inputs pkgs;
              hostname = "gg-linux";
              lib = hmLib;
            };
            modules = [
              ./modules/users/guangzong.nix
              {
                home = {
                  username = "guangzong";
                  homeDirectory =
                    let
                      envHome = builtins.getEnv "HOME";
                    in
                    if envHome != "" then envHome else "/home/guangzong";
                };
              }
            ];
          };
      };
    };
}
