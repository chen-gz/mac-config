{
  inputs,
  username,
  hostname,
  ...
}:
{
  imports = [
    ./system.nix
    ./homebrew.nix
    inputs.nix-homebrew.darwinModules.nix-homebrew
    inputs.home-manager.darwinModules.home-manager
  ];

  nix-homebrew = {
    enable = true;
    enableRosetta = false;
    user = username;
    autoMigrate = true;
    mutableTaps = true;
  };

  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    backupFileExtension = "backup";
    extraSpecialArgs = {
      inherit inputs username hostname;
    };
    users."${username}" = {
      imports = [ ../guangzong.nix ];
    };
  };
}
