{
  lib,
  pkgs,
  ...
}:
{
  home.packages =
    with pkgs;
    [
      libfido2 # 提供 FIDO2 支持的库
      just
      devenv
      just-lsp
      nil # Nix 语言服务器 (LSP)
      pay-respects
      nix-index
      ripgrep
      fd
      btop
      yazi
      hexyl
      jql
      duf
      dust
      smartmontools
      zig
      zls
      sequoia-sq
      lazyjj
      mdcat
      elan
      python3Packages.huggingface-hub
    ]
    ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [
      python3
      ghostty
      google-chrome
      lmstudio
      telegram-desktop
      antigravity-acp
      waybar
      nerd-fonts.jetbrains-mono
    ];
}
