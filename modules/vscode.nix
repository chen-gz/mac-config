{ lib, pkgs, ... }:
{
  programs.vscode = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
    enable = true;
    package =
      (pkgs.runCommand "vscode-1.0.0" {
        meta.mainProgram = "code";
      } "mkdir -p $out/bin; touch $out/bin/code; chmod +x $out/bin/code")
      // {
        pname = "vscode";
        version = "1.0.0";
      };
    profiles.default.extensions = with pkgs.vscode-extensions; [
      leanprover.lean4
    ];
  };
}
