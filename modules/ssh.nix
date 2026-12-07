{
  pkgs,
  lib,
  options,
  ...
}:
{
  programs.ssh = {
    enable = true;
    package = pkgs.openssh;
    enableDefaultConfig = false;
  }
  // (
    if options.programs.ssh ? settings then
      {
        settings = {
          "*" = {
            ControlMaster = "auto";
            ControlPath = "~/.ssh/sockets/%C";
            ControlPersist = "10m";
          };
        };
      }
    else
      {
        matchBlocks = {
          "*" = {
            controlMaster = "auto";
            controlPath = "~/.ssh/sockets/%C";
            controlPersist = "10m";
          };
        };
      }
  );

  # Ensure ~/.ssh and ~/.ssh/sockets exist with strict permissions for ControlPath
  home.activation.ensureSshSocketsDir = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    $DRY_RUN_CMD mkdir -p "$HOME/.ssh/sockets"
    $DRY_RUN_CMD chmod 700 "$HOME/.ssh" "$HOME/.ssh/sockets"
  '';
}
