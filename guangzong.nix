{
  pkgs,
  lib,
  hostname ? "gg-linux",
  ...
}:
{
  imports = [
    ./modules/home.nix
  ];

  programs.git.settings.user = {
    name = "Guangzong Chen";
    email = "chen@ggeta.com";
    signingkey = "20AE4BA8FF696FB5E21AE9D0636538D58AF1006D";
  };

  programs.fish.shellAliases = {
    gg_update = "~/.config/nix-darwin/zig-out/bin/bootstrap update && ~/.config/nix-darwin/zig-out/bin/bootstrap deploy ${hostname}";
    gg_deploy = "~/.config/nix-darwin/zig-out/bin/bootstrap deploy ${hostname}";
    gg_clean = "~/.config/nix-darwin/zig-out/bin/bootstrap clean";
  }
  // lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
    # NixOS 系统层独立更新命令 (仅更新内核、驱动与系统服务，不动用户层)
    gg_nixos = "~/.config/nix-darwin/zig-out/bin/bootstrap deploy nixos";
    gg_nixos_update = "~/.config/nix-darwin/zig-out/bin/bootstrap update-nixos";
  };

  # Sequoia/GPG activation
  home.activation = {
    ensureGitSshRemote = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      $DRY_RUN_CMD ${pkgs.git}/bin/git -C "$HOME/.config/nix-darwin" remote set-url origin git@github.com:chen-gz/mac-config.git 2>/dev/null || true
    '';

    importGpgKeys = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      GPG_KEY_ID="20AE4BA8FF696FB5E21AE9D0636538D58AF1006D"
      # 使用 Sequoia 的 chameleon 接口替代原生 gpg
      ($DRY_RUN_CMD ${pkgs.sequoia-chameleon-gnupg}/bin/gpg --list-keys $GPG_KEY_ID >/dev/null 2>&1 ||
        $DRY_RUN_CMD ${pkgs.sequoia-chameleon-gnupg}/bin/gpg --keyserver hkps://keys.openpgp.org --recv-keys $GPG_KEY_ID) || true

      # Set ultimate trust (Sequoia Chameleon 会尽量兼容这些操作)
      echo "$GPG_KEY_ID:6:" | $DRY_RUN_CMD ${pkgs.sequoia-chameleon-gnupg}/bin/gpg --import-ownertrust || true

      # 同时也导入原生 gpg 密钥库以建立 YubiKey 等智能卡的硬件密钥存根 (Smartcard/YubiKey stubs)
      ($DRY_RUN_CMD ${pkgs.gnupg}/bin/gpg --list-keys $GPG_KEY_ID >/dev/null 2>&1 ||
        $DRY_RUN_CMD ${pkgs.gnupg}/bin/gpg --keyserver hkps://keys.openpgp.org --recv-keys $GPG_KEY_ID) || true
      echo "$GPG_KEY_ID:6:" | $DRY_RUN_CMD ${pkgs.gnupg}/bin/gpg --import-ownertrust || true

      # 触发 card-status 以让 gpg-agent 建立硬件智能卡私钥存根（仅本地非 SSH 转发会话运行，避免覆盖 Mac 转发来的 socket）
      if [ -z "''${SSH_CONNECTION:-}" ]; then
        $DRY_RUN_CMD ${pkgs.gnupg}/bin/gpg --card-status >/dev/null 2>&1 || true
      fi

      ${lib.optionalString pkgs.stdenv.hostPlatform.isDarwin ''
        # 仅在 macOS 上按需导入加密软子密钥；Linux 端不保存任何软件私钥，本地用 YubiKey、远程用 Mac SSH/GPG 转发
        SUBKEYS_FILE="$HOME/.config/nix-darwin/keys/gpg_subkeys.gpg"
        if [ -f "$SUBKEYS_FILE" ]; then
          DECRYPTED_KEYS=$(${pkgs.gnupg}/bin/gpg --quiet -d "$SUBKEYS_FILE" 2>/dev/null || true)
          if [ -n "$DECRYPTED_KEYS" ]; then
            rm -f "$HOME/.gnupg/private-keys-v1.d/"*.key 2>/dev/null || true
            echo "$DECRYPTED_KEYS" | $DRY_RUN_CMD ${pkgs.sequoia-sq}/bin/sq key import 2>/dev/null || true
            echo "$DECRYPTED_KEYS" | $DRY_RUN_CMD ${pkgs.gnupg}/bin/gpg --import 2>/dev/null || true
            $DRY_RUN_CMD ${pkgs.gnupg}/bin/gpg-connect-agent reloadagent /bye >/dev/null 2>&1 || true
          fi
        fi
      ''}
    '';
  };
}
