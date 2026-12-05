{ ... }:

{
  homebrew = {
    enable = true;
    onActivation.cleanup = "uninstall";
    onActivation.autoUpdate = true;
    onActivation.upgrade = true;

    brews = [
      "kcov"
    ];
    taps = [
    ];
    casks = [
      "google-chrome"
      "duckduckgo"
      "jellyfin-media-player"
      "iina"
      "google-drive"
      "ghostty"
      "zed"
      "db-browser-for-sqlite"
      "stats"
      "monitorcontrol"
      "fluor"
      "jordanbaird-ice"
      "tailscale-app"
      "telegram"
      "bitwarden"
      "antigravity"
      "antigravity-cli"
      "chatgpt"
      "obs"
      "signal"
      "visual-studio-code"
      "linear"
    ];
    masApps = {
    };
  };
}
