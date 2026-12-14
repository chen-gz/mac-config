{
  pkgs,
  lib,
  config,
  ...
}:
{
  programs.ssh = {
    enable = true;
    package = pkgs.openssh;
    enableDefaultConfig = false;
    settings = {
      "*" = {
        AddKeysToAgent = "no";
        ControlMaster = "auto";
        ControlPath = "~/.ssh/sockets/%C";
        ControlPersist = "10m";
        ServerAliveInterval = 60;
        ServerAliveCountMax = 3;
      };
    }
    // lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
      # 在连接 NixOS 并绑定 RemoteForward 前，先幂等拉起 Mac 的 gpg-agent 以确保 S.gpg-agent.extra 存在
      ensureMacGpgAgent = lib.hm.dag.entryBefore [ "nixos" ] {
        header = "Match originalhost nixos exec \"${pkgs.gnupg}/bin/gpgconf --launch gpg-agent\"";
        RemoteForward = [
          "/run/user/1000/gnupg/S.gpg-agent ${config.home.homeDirectory}/.gnupg/S.gpg-agent.extra"
        ];
      };

      # 从 macOS 连接 NixOS 时自动转发 SSH Agent，Linux 端无需保存任何软件私钥
      "nixos" = {
        HostName = "10.0.0.93";
        User = "guangzong";
        ForwardAgent = true;
      };

      # 从 macOS 连接本地 Mac mini (有线网卡，gg-mac-mini)
      "mini" = {
        HostName = "10.0.0.107";
        User = "guangzong";
        ForwardAgent = true;
      };
    };
  };

  # Ensure ~/.ssh and ~/.ssh/sockets exist with strict permissions for ControlPath
  home.activation.ensureSshSocketsDir = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    $DRY_RUN_CMD mkdir -p "$HOME/.ssh/sockets"
    $DRY_RUN_CMD chmod 700 "$HOME/.ssh" "$HOME/.ssh/sockets"
  '';
}
