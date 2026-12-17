{ lib, pkgs, ... }:
{
  programs.eza = {
    enable = true;
    icons = "auto";
    git = true;
  };

  programs.fish = {
    enable = true;

    shellAliases = {
      ls = "eza --icons --git";
      # lst = "eza --icons --git --tree";
      cat = "bat";
      vi = "hx";
      lg = "lazygit";
      lj = "lazyjj";
      nixconf = "cd ~/.config/nix-darwin";

      push = "if test (jj log -r @ --no-graph -T empty) = true; jj bookmark set main -r @-; else; jj bookmark set main -r @; end; and jj git push";
      dr = "devenv tasks run";
      ds = "devenv shell";
      top = "btop";
      jq = "jql";
      df = "duf";
      du = "dust";
      hexdump = "hexyl";
      gpgcard = "${pkgs.gnupg}/bin/gpg --card-status";
      dcgen = "devenv eval devcontainer.settings | jq '\"devcontainer.settings\"' > .devcontainer.json";
    }
    // lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
      # Media Stack Services Control (macOS LaunchAgents)
      # Radarr / Sonarr 默认不随开机启动 (RunAtLoad = false)，兼容“已加载未运行”与“已 bootout 卸载”两种状态
      radarr-start = "launchctl print gui/(id -u)/org.nixos.radarr >/dev/null 2>&1; or launchctl bootstrap gui/(id -u) ~/Library/LaunchAgents/org.nixos.radarr.plist; and launchctl kickstart gui/(id -u)/org.nixos.radarr";
      radarr-stop = "launchctl bootout gui/(id -u) ~/Library/LaunchAgents/org.nixos.radarr.plist";
      sonarr-start = "launchctl print gui/(id -u)/org.nixos.sonarr >/dev/null 2>&1; or launchctl bootstrap gui/(id -u) ~/Library/LaunchAgents/org.nixos.sonarr.plist; and launchctl kickstart gui/(id -u)/org.nixos.sonarr";
      sonarr-stop = "launchctl bootout gui/(id -u) ~/Library/LaunchAgents/org.nixos.sonarr.plist";
      prowlarr-start = "launchctl bootstrap gui/(id -u) ~/Library/LaunchAgents/org.nixos.prowlarr.plist";
      prowlarr-stop = "launchctl bootout gui/(id -u) ~/Library/LaunchAgents/org.nixos.prowlarr.plist";
      sabnzbd-start = "launchctl bootstrap gui/(id -u) ~/Library/LaunchAgents/org.nixos.sabnzbd.plist";
      sabnzbd-stop = "launchctl bootout gui/(id -u) ~/Library/LaunchAgents/org.nixos.sabnzbd.plist";

      # Direct foreground running
      radarr-run = "/Applications/Radarr.app/Contents/MacOS/Radarr -nobrowser";
      sonarr-run = "/Applications/Sonarr.app/Contents/MacOS/Sonarr -nobrowser";
      prowlarr-run = "/Applications/Prowlarr.app/Contents/MacOS/Prowlarr -nobrowser";
      sabnzbd-run = "/Applications/SABnzbd.app/Contents/MacOS/SABnzbd --browser 0";

      # Media Stack Database & Config Backup & Restore
      media-backup = "~/.config/nix-darwin/zig-out/bin/backup media";
      media-restore = "~/.config/nix-darwin/zig-out/bin/backup restore-media";

      # GitHub Mirror Backup
      github-backup = "~/.config/nix-darwin/zig-out/bin/backup github";

      # Unified Full Backup (Media Stack + GitHub)
      backup-all = "~/.config/nix-darwin/zig-out/bin/backup all";
    };

    functions = {
      gpgrestart = ''
        if test -z "$SSH_CONNECTION"
          ${pkgs.gnupg}/bin/gpg-connect-agent reloadagent /bye
        else
          echo "Skipping local gpg-agent reload inside forwarded SSH session"
        end
      '';

      y = ''
        set tmp (mktemp -t "yazi-cwd.XXXXXX")
        yazi $argv --cwd-file="$tmp"
        if set cwd (command cat -- "$tmp"); and [ -n "$cwd" ]; and [ "$cwd" != "$PWD" ]
          builtin cd -- "$cwd"
        end
        rm -f -- "$tmp"
      '';
    }
    // lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
      gpgstub = ''
        if test -n "$SSH_CONNECTION"
          echo "Skipping local YubiKey stub reset inside forwarded SSH session" >&2
          return 1
        end
        ${pkgs.gnupg}/bin/gpg --card-status >/dev/null; or return 1
        rm -f ~/.gnupg/private-keys-v1.d/*.key
        ${pkgs.gnupg}/bin/gpg --card-status
        ${pkgs.gnupg}/bin/gpg-connect-agent reloadagent /bye
      '';

      _yubikey_serial = ''
        if set -q argv[1]
          echo $argv[1]
          return 0
        end
        set -l serial (${pkgs.gnupg}/bin/gpg --card-status 2>/dev/null | awk '/Serial number/ {print $NF; exit}')
        if test -z "$serial"
          echo "No YubiKey detected (pass serial manually, e.g. 22678265 or 23541421)" >&2
          return 1
        end
        echo $serial
      '';

      # 将当前已连接（或指定序列号）的 YubiKey OpenPGP PIN 交互式写入 macOS 登录钥匙串
      yubikey-pin-save = ''
        set -l serial (_yubikey_serial $argv); or return 1
        echo "Saving OpenPGP PIN for YubiKey $serial to macOS Login Keychain..."
        /usr/bin/security add-generic-password -U -s yubikey-openpgp-pin -a "$serial" -w
      '';

      # 从 macOS 登录钥匙串删除当前已连接（或指定序列号）的 YubiKey PIN
      yubikey-pin-clear = ''
        set -l serial (_yubikey_serial $argv); or return 1
        /usr/bin/security delete-generic-password -s yubikey-openpgp-pin -a "$serial"
      '';
    };

    interactiveShellInit = ''
      set -g fish_greeting ""
      set -g fish_key_bindings fish_default_key_bindings
      set -gx DIRENV_LOG_FORMAT ""
      fish_add_path ~/.local/bin
      fish_add_path ~/.cargo/bin
      fish_add_path ~/.elan/bin
      ${lib.optionalString pkgs.stdenv.hostPlatform.isDarwin ''
        # macOS (nix-darwin) 下需要把 Nix 系统路径前置；Linux (NixOS) 不可前置，否则会覆盖 /run/wrappers/bin/sudo
        if test -d /run/current-system/sw/bin
            fish_add_path --prepend --global /run/current-system/sw/bin
        end

        # Homebrew setup
        if test -d /opt/homebrew/bin
            eval (/opt/homebrew/bin/brew shellenv)
        else if test -d /usr/local/bin
            eval (/usr/local/bin/brew shellenv)
        end

        # 确保打开终端时 Mac gpg-agent 已就绪（生成 S.gpg-agent.extra / S.gpg-agent.ssh）
        ${pkgs.gnupg}/bin/gpgconf --launch gpg-agent >/dev/null 2>&1; or true
      ''}
      set -x GPG_TTY (tty)
      if test -n "$SSH_CONNECTION" -a -S ~/.gnupg/S.gpg-agent.ssh.forward
          # We are on the remote host via GPG agent SSH forwarding
          set -x SSH_AUTH_SOCK ~/.gnupg/S.gpg-agent.ssh.forward
      else if test -z "$SSH_CONNECTION"; or test -z "$SSH_AUTH_SOCK"
          # Local host (override macOS launchd ssh-agent) or remote without a forwarded agent
          set -x SSH_AUTH_SOCK (${pkgs.gnupg}/bin/gpgconf --list-dirs agent-ssh-socket)
      end

      pay-respects fish | source

      ${lib.optionalString pkgs.stdenv.hostPlatform.isDarwin ''
        if test -f ~/.orbstack/shell/init2.fish
            source ~/.orbstack/shell/init2.fish
        end
      ''}
    '';
  };
}
