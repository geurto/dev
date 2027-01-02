{
  lib,
  isLaptop ? false,
  ...
}:

let
  cursorSize = if isLaptop then 20 else 24;
in
{
  wayland.windowManager.hyprland = {
    enable = true;
    # Hyprland 0.57+ only reads hyprland.lua; a hyprland.conf is ignored.
    configType = "lua";
    settings = {
      env = [
        {
          _args = [
            "XCURSOR_THEME"
            "Adwaita"
          ];
        }
        {
          _args = [
            "XCURSOR_SIZE"
            (toString cursorSize)
          ];
        }
      ];

      config = {
        general = {
          border_size = 1;
          gaps_in = 6;
          gaps_out = 6;
          col = {
            active_border = "rgba(3c4841ff)";
            inactive_border = "rgba(2e383cff)";
          };
          layout = "dwindle";
        };

        decoration = {
          rounding = 5;
          blur.enabled = false;
          shadow.enabled = false;
        };

        animations.enabled = false;

        input = {
          follow_mouse = 1;
          kb_layout = "us";
          kb_variant = "intl";
          touchpad = {
            natural_scroll = true;
            tap_to_click = true;
          };
        };

        dwindle = {
          preserve_split = true;
          force_split = 2;
        };

        misc = {
          disable_hyprland_logo = true;
          disable_splash_rendering = true;
        };
      };

      monitor = {
        output = "";
        mode = "preferred";
        position = "auto";
        scale = 1;
      };

      # A list, so that other modules (claude-remote.nix) can add handlers.
      on = [
        {
          _args = [
            "hyprland.start"
            (lib.generators.mkLuaInline ''
              function()
                hl.exec_cmd("dbus-update-activation-environment --systemd WAYLAND_DISPLAY XDG_CURRENT_DESKTOP DISPLAY HYPRLAND_INSTANCE_SIGNATURE")
                hl.exec_cmd("gsettings set org.gnome.desktop.interface color-scheme 'prefer-dark'")
                hl.exec_cmd("nm-applet --indicator")
                hl.exec_cmd("hyprpaper")
                hl.exec_cmd("waybar")
                hl.exec_cmd("wlsunset -l 51.9 -L 4.4 -t 2800 -T 6500")
              end'')
          ];
        }
      ];
    };

    extraConfig = builtins.readFile ./hyprland-binds.lua;
  };
}
