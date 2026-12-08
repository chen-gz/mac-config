args@{ pkgs, ... }:
let
  chameleonPkg = args.pkgs-unstable.sequoia-chameleon-gnupg or pkgs.sequoia-chameleon-gnupg;
in
{
  programs.jujutsu = {
    enable = true;
    settings = {
      user = {
        name = "Guangzong Chen";
        email = "chen@ggeta.com";
      };
      ui = {
        default-command = "log";
        pager = "delta";
        diff-formatter = ":git";
      };
      signing = {
        sign-all = true;
        backend = "gpg";
        key = "20AE4BA8FF696FB5E21AE9D0636538D58AF1006D";
        backends.gpg.program = "${chameleonPkg}/bin/gpg";
      };
    };
  };
}
