{ hostname, ... }:
{
  # --- 系统层配置 (仅对 macOS 生效) ---
  system.defaults = {
    dock.orientation = "left";
  };

  # --- 用户层配置 (Home Manager) ---
  home-manager.extraSpecialArgs = { inherit hostname; };
  home-manager.users.guangzong = {
    imports = [
      ./modules/users/guangzong.nix
    ];
  };
}
