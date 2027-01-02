{
  config,
  pkgs,
  inputs,
  system,
  isLaptop ? false,
  ...
}:

let
  # Neovim built by the dev flake (same config as Ubuntu)
  neovim = inputs.dev.packages.${system}.neovim;

  # Shared terminal config — ground truth lives in nix/terminal-tools/config.nix
  termConfig = inputs.dev.lib.${system}.makeTerminalConfig pkgs;

  # Per-display size tuning — laptop (1080p) uses smaller values than the
  # 1440p desktop monitor where the defaults were originally calibrated.
  fontSize = if isLaptop then 11 else 13;
  cursorSize = if isLaptop then 20 else 24;

  # Papirus-Dark with its panel/status icons (nm-applet etc.) recolored to
  # the Everforest palette used by waybar.
  papirusEverforest = pkgs.runCommand "papirus-everforest" { } ''
    icons=$out/share/icons
    mkdir -p $icons
    # Papirus-Dark symlinks most contexts into ../../Papirus, so ship both
    cp -a ${pkgs.papirus-icon-theme}/share/icons/Papirus $icons/Papirus
    cp -a ${pkgs.papirus-icon-theme}/share/icons/Papirus-Dark $icons/Papirus-Everforest
    chmod -R u+w $out
    cd $icons/Papirus-Everforest
    sed -i 's/^Name=.*/Name=Papirus-Everforest/' index.theme
    for d in */panel */status */symbolic; do
      if [ -L "$d" ]; then
        target=$(readlink -f "$d")
        rm "$d"
        cp -rL "$target" "$d"
        chmod -R u+w "$d"
      fi
      find "$d" -type f -name '*.svg' -exec sed -i \
        -e 's/ColorScheme-Text { color:#[0-9a-fA-F]*/ColorScheme-Text { color:#7fbbb3/' \
        -e 's/ColorScheme-NegativeText { color:#[0-9a-fA-F]*/ColorScheme-NegativeText { color:#e67e80/' \
        -e 's/ColorScheme-NeutralText { color:#[0-9a-fA-F]*/ColorScheme-NeutralText { color:#e69875/' \
        -e 's/ColorScheme-PositiveText { color:#[0-9a-fA-F]*/ColorScheme-PositiveText { color:#a7c080/' \
        {} +
    done
  '';
in
{
  imports = [
    ./hyprland.nix
    ./hyprlock.nix
    ./waybar.nix
  ];
  home.username = "peter";
  home.homeDirectory = "/home/peter";
  home.stateVersion = "25.05";

  # ── Packages ──────────────────────────────────────────────────────────────
  home.packages = [
    neovim
    pkgs.fzf
  ]
  ++ termConfig.extraPackages
  ++ (with pkgs; [
    # Networking / infra (alongside Tailscale)
    wireguard-tools

    # Build tools for Rust / C++ / Python work
    pkg-config
    gcc
    cmake
    ninja
    python3
    python3Packages.pip
    python3Packages.virtualenv
  ]);

  # ── Ghostty terminal ──────────────────────────────────────────────────────
  programs.ghostty = {
    enable = true;
    settings = {
      font-family = "JetBrainsMono Nerd Font";
      font-size = fontSize;
      theme = "Everforest Dark Hard";
      window-decoration = "none";
      background-opacity = 0.95;
      cursor-style = "block";
      shell-integration = "zsh";
      mouse-scroll-multiplier = 1.0;
    };
  };

  # ── Zsh (config from nix/terminal-tools/config.nix) ──────────────────────
  programs.zsh = {
    enable = true;
    dotDir = "${config.xdg.configHome}/zsh";
    autosuggestion.enable = true;
    syntaxHighlighting.enable = true;
    enableCompletion = true;

    shellAliases = termConfig.shellAliases // {
      # NixOS-specific helpers (not relevant on Ubuntu)
      # $(hostname) expands at run-time, matching the flake target name
      # (nixos-pc or nixos-laptop as set by networking.hostName).
      rebuild = "sudo nixos-rebuild switch --flake $HOME/repos/dev/nixos#$(hostname)";
      update = "sudo nixos-rebuild switch --flake $HOME/repos/dev/nixos#$(hostname) --upgrade";
      ros = "source /opt/ros/jazzy/setup.zsh";
    };

    initContent = termConfig.zshInitExtra;
  };

  # ── Tmux (config from nix/terminal-tools/config.nix) ─────────────────────
  programs.tmux = {
    enable = true;
    # home-manager manages the shell setting; tmuxConf covers everything else.
    extraConfig = termConfig.tmuxConf;
  };

  # ── Starship prompt (settings from nix/terminal-tools/config.nix) ─────────
  programs.starship = {
    enable = true;
    settings = termConfig.starshipSettings;
  };

  # ── Git config ──────────────────────────────────────────────────────────
  programs.git = {
    enable = true;

    signing = {
      key = "~/.ssh/signing.pub";
      signByDefault = true;
    };

    settings = {
      gpg.format = "ssh";
    };
  };

  # ── SSH agent (systemd user service) ────────────────────────────────────
  services.ssh-agent.enable = true;

  # Force SSH/git to prompt in the terminal instead of spawning a GUI dialog.
  # Without this, SSH_ASKPASS may be picked up from the system (e.g. via
  # gnome-keyring started by PAM/SDDM) and open a popup that blocks paste.
  home.sessionVariables = {
    SSH_ASKPASS = "";
    GIT_TERMINAL_PROMPT = "1";
  };

  # ── SSH ───────────────────────────────────────────────────────────────────
  programs.ssh = {
    enable = true;
    enableDefaultConfig = false;
    settings."github.com" = {
      IdentityFile = "~/.ssh/id_ed25519";
      IdentitiesOnly = true;
    };
    settings."*" = {
      AddKeysToAgent = "yes";
      ServerAliveInterval = 60;
      ServerAliveCountMax = 3;
    };
  };

  # ── Icons ─────────────────────────────────────────────────────────────────
  gtk = {
    enable = true;
    iconTheme = {
      package = papirusEverforest;
      name = "Papirus-Everforest";
    };
  };

  # ── Cursor ────────────────────────────────────────────────────────────────
  home.pointerCursor = {
    enable = true;
    gtk.enable = true;
    package = pkgs.adwaita-icon-theme;
    name = "Adwaita";
    size = cursorSize;
    hyprcursor = {
      enable = true;
      size = cursorSize;
    };
  };

  # ── Tofi launcher ────────────────────────────────────────────────────────
  xdg.configFile."tofi/config".text = ''
    width = 100%
    height = 100%
    border-width = 0
    outline-width = 0
    padding-left = 35%
    padding-top = 35%
    result-spacing = 25
    num-results = 5
    font = monospace
    background-color = #1e2326dd
    text-color = #859289ff
    prompt-color = #a7c080ff
    selection-color = #d3c6aaff
    selection-background = #2e383cff
    selection-match-color = #dbbc7fff
  '';

  # ── XDG ───────────────────────────────────────────────────────────────────
  xdg.enable = true;
  xdg.mimeApps = {
    enable = true;
    defaultApplications = { };
  };

  # ── Hypridle (idle / lock) ───────────────────────────────────────────────
  services.hypridle = {
    enable = true;
    settings = {
      general = {
        after_sleep_cmd = "hyprctl dispatch 'hl.dsp.dpms({ action = \"on\" })'";
        ignore_dbus_inhibit = false;
        lock_cmd = "hyprlock";
      };
      listener = [
        {
          timeout = 600;
          on-timeout = "hyprlock";
        }
        {
          timeout = 900;
          on-timeout = "systemctl suspend";
        }
      ];
    };
  };

  programs.home-manager.enable = true;
}
