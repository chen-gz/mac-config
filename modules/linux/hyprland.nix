{ lib, pkgs, ... }:
{
  config = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
    xdg.configFile."hypr/hyprland.conf" = {
      source = ./hyprland.conf;
      force = true;
    };
  };
}
