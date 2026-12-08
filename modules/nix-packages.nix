args@{
  lib,
  pkgs,
  ...
}:
let
  pkgsUnstable = args.pkgs-unstable or pkgs;
in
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
      openssh # 确保使用的是最新的 openssh
      sequoia-sq
      lazyjj
      mdcat
      elan
      python3Packages.huggingface-hub
    ]
    ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [
      python3
      lmstudio
      telegram-desktop
      pkgsUnstable.antigravity-acp
      waybar
      nerd-fonts.jetbrains-mono
    ];
}
