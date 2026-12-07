{
  projectRootFile = "flake.nix";

  programs = {
    deadnix.enable = true;
    just.enable = true;
    nixfmt.enable = true;
    shellcheck = {
      enable = true;
      excludes = [ ".envrc" ];
    };
    shfmt = {
      enable = true;
      indent_size = 4;
    };
    statix.enable = true;
  };

  # Not shfmt's defaults: the existing scripts are formatted this way.
  settings.formatter.shfmt.options = [
    "-ci"
    "-sr"
  ];
}
