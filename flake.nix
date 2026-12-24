{
  description = "Cross-platform NixOS, nix-darwin, and Home Manager configuration";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixpkgs-unstable";
    nixpkgs-nixos.url = "github:nixos/nixpkgs/nixos-26.11";
    nix-darwin.url = "github:nix-darwin/nix-darwin";
    nix-darwin.inputs.nixpkgs.follows = "nixpkgs";
    home-manager.url = "github:nix-community/home-manager";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";
    nix-homebrew.url = "github:zhaofengli/nix-homebrew";
    neverest.url = "github:pimalaya/neverest/v1.0.0";
    himalaya.url = "github:pimalaya/himalaya/v3.0.0";
    himalaya-tui.url = "github:pimalaya/himalaya-tui";
    carillon.url = "github:pimalaya/carillon/v1.0.0";
  };

  outputs =
    inputs@{
      self,
      nix-darwin,
      nixpkgs,
      nixpkgs-nixos,
      home-manager,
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
          ];
        };
      };

      # NixOS 系统层配置 (独立管理内核、驱动、系统服务等，不耦合用户层)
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
          ];
        };
      };

      # Linux 用户层配置 (独立 Home Manager，无需 sudo)
      homeConfigurations = {
        "gg-linux" =
          let
            system =
              if builtins ? currentSystem && builtins.hasAttr builtins.currentSystem nixpkgs.legacyPackages then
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
              ./guangzong.nix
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
