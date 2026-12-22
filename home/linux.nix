{ ... }:

{
  imports = [ ./common.nix ];

  programs.tmux = {
    enable = true;
    terminal = "tmux-256color";
    mouse = true;
  };

  # Set at first activation; do not change during upgrades.
  home.stateVersion = "25.11";
}
