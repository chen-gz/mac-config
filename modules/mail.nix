{
  config,
  hostname,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  # 修改以下变量填入你的真实邮箱（其余配置会自动复用）：
  gmailAddress = "ggzongchen@gmail.com";
  # iCloud+ 自定义域名邮件：发件地址 (email) 用自定义域名，但 IMAP/SMTP 登录认证仍需使用主 @icloud.com 账号
  icloudEmail = "chen@ggeta.com";
  icloudUser = "guangzongchen"; # 主 @icloud.com 地址的 @ 前缀

  icloudLoginAddress = "${icloudUser}@icloud.com";
  displayName = "Guangzong Chen";
  keychainService = "himalaya-mail-password";
  storeRoot = "~/.local/state/neverest";

  pwdCmd = account: "/usr/bin/security find-generic-password -s ${keychainService} -a ${account} -w";

  # 在交互式 SSH 会话中，若 login.keychain-db 处于锁定状态，自动提示解锁一次
  ensureKeychainUnlocked = pkgs.writeShellScript "ensure-keychain-unlocked" ''
    if [ -n "''${SSH_CONNECTION:-}''${SSH_TTY:-}" ] && [ -t 0 ]; then
      kc="$HOME/Library/Keychains/login.keychain-db"
      if ! /usr/bin/security show-keychain-info "$kc" >/dev/null 2>&1; then
        echo "SSH session detected and login keychain is locked; unlocking..." >&2
        exec /usr/bin/security unlock-keychain "$kc"
      fi
    fi
  '';

  system = pkgs.stdenv.hostPlatform.system;
  neverestRaw = inputs.neverest.packages.${system}.default;
  himalayaPkg = inputs.himalaya.packages.${system}.default;
  himalayaTuiRaw = inputs.himalaya-tui.packages.${system}.default;
  carillonRaw = inputs.carillon.packages.${system}.default;

  neverestPkg = pkgs.symlinkJoin {
    name = "neverest";
    paths = [ neverestRaw ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram $out/bin/neverest \
        --run 'case "''${1:-}" in manuals|completions|help|-h|--help|-V|--version) ;; *) ${ensureKeychainUnlocked} || exit 1 ;; esac'
    '';
  };

  carillonPkg = pkgs.symlinkJoin {
    name = "carillon";
    paths = [ carillonRaw ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram $out/bin/carillon \
        --run 'case "''${1:-}" in manuals|completions|help|-h|--help|-V|--version) ;; *) ${ensureKeychainUnlocked} || exit 1 ;; esac'
    '';
  };

  pullSyncScript = pkgs.writeShellScript "carillon-pull-sync" ''
    set -u
    account="$1"
    rc=0
    ${neverestRaw}/bin/neverest -c "$HOME/.config/neverest/pull.toml" \
      sync -a "$account" -m INBOX --bodies listed --download-order newest || rc=$?
    # pull.toml disables IMAP writes and overwrites capabilities in pimdir.db;
    # always restore full capabilities offline via --queue-only with config.toml
    # (even on rc=3/4, in case capabilities were updated before stopping).
    ${neverestRaw}/bin/neverest -c "$HOME/.config/neverest/config.toml" \
      sync --queue-only -a "$account" || {
      qrc=$?
      [ "$rc" -eq 0 ] && rc=$qrc
    }
    exit "$rc"
  '';

  pullSyncCmd = account: "${pullSyncScript} ${account}";

  # himalaya-tui 目前依赖 io-pimdir 0.18.1，而 neverest v1.0.0 / himalaya v3.0.0 使用 io-pimdir 1.0.0。
  # 在上游 himalaya-tui 升级到 io-pimdir 1.0.0 之前，默认让 TUI 使用独立配置直连 IMAP/SMTP，
  # 避免读写同一个 pimdir 存储时触发 store-version 报错。
  himalayaTuiPkg = pkgs.symlinkJoin {
    name = "himalaya-tui";
    paths = [ himalayaTuiRaw ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram $out/bin/himalaya-tui \
        --run 'case "''${1:-}" in manuals|completions|help|-h|--help|-V|--version) ;; *) ${ensureKeychainUnlocked} || exit 1; case " $* " in *" -c "*|*" --config "*) ;; *) set -- -c "$HOME/.config/himalaya-tui/config.toml" "$@" ;; esac ;; esac'
    '';
  };
in
{
  config = lib.mkIf (pkgs.stdenv.hostPlatform.isDarwin && hostname == "gg-mac-mini") {
    home.packages = [
      neverestPkg
      himalayaPkg
      himalayaTuiPkg
      carillonPkg
    ];

    # Neverest v1.0.0：同步 Gmail + iCloud 到共享的 pimdir 本地存储
    xdg.configFile."neverest/config.toml".text = ''
      [accounts.gmail]
      store.root = "${storeRoot}"
      # 邮箱历史很大时可取消注释，仅同步最近 90 天：
      # mail.filter.since = "90d"

      imap.server = "imaps://imap.gmail.com:993"
      imap.sasl.plain.username = "${gmailAddress}"
      imap.sasl.plain.password.command = "${pwdCmd "gmail"}"

      smtp.server = "smtps://smtp.gmail.com:465"
      smtp.sasl.plain.username = "${gmailAddress}"
      smtp.sasl.plain.password.command = "${pwdCmd "gmail"}"

      [accounts.icloud]
      store.root = "${storeRoot}"
      # mail.filter.since = "90d"

      imap.server = "imaps://imap.mail.me.com:993"
      imap.sasl.plain.username = "${icloudUser}"
      imap.sasl.plain.password.command = "${pwdCmd "icloud"}"

      smtp.server = "smtp://smtp.mail.me.com:587"
      smtp.starttls = true
      smtp.sasl.plain.username = "${icloudLoginAddress}"
      smtp.sasl.plain.password.command = "${pwdCmd "icloud"}"
    '';

    # Neverest 只拉取配置（供 Carillon 收到新邮件时自动调用）：
    # - 禁止向远端推送任何本地修改（flag/item/collection 全部设为 false）
    # - 不配置 smtp，本地待发送邮件保持 pending，等待你手动执行 `neverest sync`
    xdg.configFile."neverest/pull.toml".text = ''
      [accounts.gmail]
      store.root = "${storeRoot}"

      imap.server = "imaps://imap.gmail.com:993"
      imap.sasl.plain.username = "${gmailAddress}"
      imap.sasl.plain.password.command = "${pwdCmd "gmail"}"
      imap.collection.create = false
      imap.collection.delete = false
      imap.collection.rename = false
      imap.flag.update = false
      imap.item.create = false
      imap.item.delete = false
      imap.item.update = false

      [accounts.icloud]
      store.root = "${storeRoot}"

      imap.server = "imaps://imap.mail.me.com:993"
      imap.sasl.plain.username = "${icloudUser}"
      imap.sasl.plain.password.command = "${pwdCmd "icloud"}"
      imap.collection.create = false
      imap.collection.delete = false
      imap.collection.rename = false
      imap.flag.update = false
      imap.item.create = false
      imap.item.delete = false
      imap.item.update = false
    '';

    # Carillon v1.0.0：通过 IMAP IDLE 实时监听远端新邮件，触发通知 + 只拉取同步
    xdg.configFile."carillon/config.toml".text = ''
      [accounts.gmail]
      default = true
      imap.mailbox = "INBOX"
      imap.server = "imaps://imap.gmail.com:993"
      imap.sasl.plain.username = "${gmailAddress}"
      imap.sasl.plain.password.command = "${pwdCmd "gmail"}"
      imap.watch.idle.timeout = "10m"
      imap.hooks.on-message-add.notify.summary = "New Gmail from $sender"
      imap.hooks.on-message-add.notify.body = "''${subject:-no subject}"
      imap.hooks.on-message-add.command = '${pullSyncCmd "gmail"}'
      imap.hooks.on-message-add.timeout = "120s"

      [accounts.icloud]
      imap.mailbox = "INBOX"
      imap.server = "imaps://imap.mail.me.com:993"
      imap.sasl.plain.username = "${icloudUser}"
      imap.sasl.plain.password.command = "${pwdCmd "icloud"}"
      imap.watch.idle.timeout = "10m"
      imap.hooks.on-message-add.notify.summary = "New iCloud Mail from $sender"
      imap.hooks.on-message-add.notify.body = "''${subject:-no subject}"
      imap.hooks.on-message-add.command = '${pullSyncCmd "icloud"}'
      imap.hooks.on-message-add.timeout = "120s"
    '';

    # macOS LaunchAgent：登录桌面后在后台常驻运行 carillon watch（此时登录钥匙串已解锁）
    launchd.agents.carillon = {
      enable = true;
      restartTriggers = [
        config.xdg.configFile."carillon/config.toml".source
      ];
      config = {
        ProgramArguments = [
          "${carillonRaw}/bin/carillon"
          "watch"
        ];
        RunAtLoad = true;
        KeepAlive = {
          SuccessfulExit = false;
        };
        ThrottleInterval = 60;
        ProcessType = "Background";
        StandardOutPath = "${config.home.homeDirectory}/Library/Logs/carillon.out.log";
        StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/carillon.err.log";
      };
    };

    # Himalaya v3.0.0：直接读取 Neverest 维护的本地 pimdir 存储
    xdg.configFile."himalaya/config.toml".text = ''
      [tui]
      keybinds = "vim"

      [accounts.gmail]
      default = true
      email = "${gmailAddress}"
      display-name = "${displayName}"
      downloads-dir = "~/Downloads"
      # Gmail SMTP 会自动保存已发邮件到 [Gmail]/Sent Mail，保持 false 避免重复
      message.send.save-copy = false

      pimdir.root = "${storeRoot}"
      pimdir.account = "gmail"

      mailbox.alias.inbox = "gmail/imap/INBOX"
      mailbox.alias.sent = "gmail/imap/[Gmail]/Sent Mail"
      mailbox.alias.drafts = "gmail/imap/[Gmail]/Drafts"
      mailbox.alias.trash = "gmail/imap/[Gmail]/Trash"
      mailbox.alias.archive = "gmail/imap/[Gmail]/All Mail"

      [accounts.icloud]
      email = "${icloudEmail}"
      display-name = "${displayName}"
      downloads-dir = "~/Downloads"
      message.send.save-copy = "sent"

      pimdir.root = "${storeRoot}"
      pimdir.account = "icloud"

      mailbox.alias.inbox = "icloud/imap/INBOX"
      mailbox.alias.sent = "icloud/imap/Sent Messages"
      mailbox.alias.drafts = "icloud/imap/Drafts"
      mailbox.alias.trash = "icloud/imap/Deleted Messages"
      mailbox.alias.archive = "icloud/imap/Archive"
    '';

    # Himalaya TUI：暂时直连 IMAP/SMTP（复用相同的 macOS 钥匙串条目）
    xdg.configFile."himalaya-tui/config.toml".text = ''
      [tui]
      keybinds = "vim"

      [tui.theme]
      preset = "default"

      [accounts.gmail]
      default = true
      email = "${gmailAddress}"
      display-name = "${displayName}"
      downloads-dir = "~/Downloads"

      imap.server = "imaps://imap.gmail.com:993"
      imap.sasl.plain.username = "${gmailAddress}"
      imap.sasl.plain.password.command = "${pwdCmd "gmail"}"

      smtp.server = "smtps://smtp.gmail.com:465"
      smtp.sasl.plain.username = "${gmailAddress}"
      smtp.sasl.plain.password.command = "${pwdCmd "gmail"}"

      mailbox.alias.inbox = "INBOX"
      mailbox.alias.sent = "[Gmail]/Sent Mail"
      mailbox.alias.drafts = "[Gmail]/Drafts"
      mailbox.alias.trash = "[Gmail]/Trash"
      mailbox.alias.archive = "[Gmail]/All Mail"

      [accounts.icloud]
      email = "${icloudEmail}"
      display-name = "${displayName}"
      downloads-dir = "~/Downloads"
      message.send.save-copy = "sent"

      imap.server = "imaps://imap.mail.me.com:993"
      imap.sasl.plain.username = "${icloudUser}"
      imap.sasl.plain.password.command = "${pwdCmd "icloud"}"

      smtp.server = "smtp://smtp.mail.me.com:587"
      smtp.starttls = true
      smtp.sasl.plain.username = "${icloudLoginAddress}"
      smtp.sasl.plain.password.command = "${pwdCmd "icloud"}"

      mailbox.alias.inbox = "INBOX"
      mailbox.alias.sent = "Sent Messages"
      mailbox.alias.drafts = "Drafts"
      mailbox.alias.trash = "Deleted Messages"
      mailbox.alias.archive = "Archive"
    '';

    programs.fish.functions = {
      # 交互式将邮箱 App-Specific Password 写入 macOS 登录钥匙串（不回显、不进 shell 历史）
      mail-password-save = ''
        if test (count $argv) -ne 1
          echo "Usage: mail-password-save <gmail|icloud>" >&2
          return 1
        end
        ${ensureKeychainUnlocked}; or return 1
        set -l account $argv[1]
        echo "Saving App-Specific Password for '$account' to macOS Login Keychain..."
        /usr/bin/security add-generic-password -U -s ${keychainService} -a "$account" -T /usr/bin/security -w
      '';

      mail-password-clear = ''
        if test (count $argv) -ne 1
          echo "Usage: mail-password-clear <gmail|icloud>" >&2
          return 1
        end
        ${ensureKeychainUnlocked}; or return 1
        set -l account $argv[1]
        /usr/bin/security delete-generic-password -s ${keychainService} -a "$account"
      '';
    };
  };
}
