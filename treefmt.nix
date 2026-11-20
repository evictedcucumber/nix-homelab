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

  # Indent case branches and put a space after redirect operators, as the scripts do.
  settings.formatter.shfmt.options = [
    "-ci"
    "-sr"
  ];
}
