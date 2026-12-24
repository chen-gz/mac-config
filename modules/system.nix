{
  pkgs,
  lib,
  username,
  ...
}:

{
  nixpkgs.config.allowUnfree = true;

  # 将核心 CLI 工具放入系统包中，确保 PATH 始终能找到它们
  environment.systemPackages = with pkgs; [
    fish
    git
  ];

  nix = {
    enable = false;
    # package = pkgs.nix;
    # settings = {
    #   experimental-features = [
    #     "nix-command"
    #     "flakes"
    #   ];
    #   warn-dirty = false;
    # };
  };

  system.primaryUser = username;

  programs.bash.enable = false;
  programs.zsh.enable = false;
  programs.fish.enable = true;

  environment.shells = [ pkgs.fish ];

  system.activationScripts.preActivation = {
    enable = true;
    text = ''
      if [ -f /etc/shells ] && [ ! -L /etc/shells ]; then
        echo "Backing up /etc/shells to /etc/shells.before-nix-darwin"
        mv /etc/shells /etc/shells.before-nix-darwin
      fi
      if [ -f /etc/bashrc ] && [ ! -L /etc/bashrc ]; then
        echo "Backing up /etc/bashrc to /etc/bashrc.before-nix-darwin"
        mv /etc/bashrc /etc/bashrc.before-nix-darwin
      fi
      if [ -f /etc/zshrc ] && [ ! -L /etc/zshrc ]; then
        echo "Backing up /etc/zshrc to /etc/zshrc.before-nix-darwin"
        mv /etc/zshrc /etc/zshrc.before-nix-darwin
      fi

      # Force update user shell to nix-managed fish
      if [ "$(dscl . -read /Users/${username} UserShell | awk '{print $2}')" != "/run/current-system/sw/bin/fish" ]; then
        echo "Updating user shell to /run/current-system/sw/bin/fish"
        dscl . -create /Users/${username} UserShell /run/current-system/sw/bin/fish
      fi
    '';
  };

  users.users."${username}" = {
    home = "/Users/${username}";
    shell = pkgs.fish;
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILhfVr5P2p/Iezng+OVxbk78va1UQ4jO0loybQWZnC6P openpgp:0x1E62D0BD"
    ];
  };

  system.defaults = {
    dock.autohide = true;
    dock.orientation = "left";
    dock.show-recents = false;
    dock.persistent-apps = [
      "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"
      # "/System/Applications/Launchpad.app"
      "/System/Applications/Mail.app"
      "/Applications/Google Chrome.app"
      "/System/Applications/Calendar.app"
      "/Applications/Ghostty.app"
      "/System/Applications/Photos.app"
    ];
    finder.AppleShowAllExtensions = true;
    finder.ShowExternalHardDrivesOnDesktop = false;
    finder.ShowPathbar = true;
    NSGlobalDomain.ApplePressAndHoldEnabled = false;
  };

  power.sleep.harddisk = 30;

  # 延长 sudo 凭据超时时间为 60 分钟，避免系统构建或更新时间过长导致重复要求输入密码
  security.sudo.extraConfig = ''
    Defaults timestamp_timeout=60
  '';

  # SSH Server configuration
  services.openssh = {
    enable = true;
    extraConfig = ''
      PasswordAuthentication no
      ChallengeResponseAuthentication no
      KbdInteractiveAuthentication no
      StreamLocalBindUnlink yes
    '';
  };

  system.stateVersion = 5;

  fonts.packages = [
    pkgs.nerd-fonts.jetbrains-mono
  ];
}
