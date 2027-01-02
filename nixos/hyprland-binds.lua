-- Keybindings, loaded from hyprland.nix via extraConfig.
-- API stubs: share/hypr/stubs/hl.meta.lua in the hyprland package.

local dsp = hl.dsp
local exec = dsp.exec_cmd

-- Core
hl.bind("SUPER + Return", exec("ghostty"))
hl.bind("SUPER + SHIFT + Q", dsp.window.close())
hl.bind("SUPER + SHIFT + C", exec("hyprctl reload"))
hl.bind("SUPER + D", exec([[cmd=$(tofi-run) && [ -n "$cmd" ] && exec sh -c "$cmd"]]))

-- Focus / move windows
for key, direction in pairs({
  H = "left",
  J = "down",
  K = "up",
  L = "right",
  left = "left",
  down = "down",
  up = "up",
  right = "right",
}) do
  hl.bind("SUPER + " .. key, dsp.focus({ direction = direction }))
  hl.bind("SUPER + SHIFT + " .. key, dsp.window.move({ direction = direction }))
end

hl.bind("SUPER + mouse:272", dsp.window.drag(), { mouse = true })
hl.bind("SUPER + mouse:273", dsp.window.resize(), { mouse = true })

-- Split orientation
hl.bind("SUPER + O", dsp.layout("preselect r"))
hl.bind("SUPER + V", dsp.layout("preselect d"))
hl.bind("SUPER + Q", dsp.layout("togglesplit"))

-- Fullscreen / floating
hl.bind("SUPER + F", dsp.window.fullscreen({ mode = "fullscreen" }))
hl.bind("SUPER + SHIFT + space", dsp.window.float({ action = "toggle" }))
hl.bind("SUPER + space", dsp.window.cycle_next({ floating = true }))

-- Workspace navigation
hl.bind("SUPER + B", dsp.focus({ workspace = "previous" }))
hl.bind("SUPER + CTRL + right", dsp.focus({ workspace = "+1" }))
hl.bind("SUPER + CTRL + left", dsp.focus({ workspace = "-1" }))

-- Scratchpad
hl.bind("SUPER + SHIFT + minus", dsp.window.move({ workspace = "special" }))
hl.bind("SUPER + minus", dsp.workspace.toggle_special())

-- Workspaces: switch / move and stay / move and follow
for i = 1, 8 do
  hl.bind("SUPER + " .. i, dsp.focus({ workspace = i }))
  hl.bind("SUPER + CTRL + " .. i, dsp.window.move({ workspace = i, follow = false }))
  hl.bind("SUPER + SHIFT + " .. i, dsp.window.move({ workspace = i }))
end

-- Brightness
hl.bind("XF86MonBrightnessDown", exec("brightnessctl set 5%-"))
hl.bind("XF86MonBrightnessUp", exec("brightnessctl set 5%+"))

-- Volume
hl.bind("XF86AudioMute", exec("pactl set-sink-mute @DEFAULT_SINK@ toggle"))
hl.bind("XF86AudioLowerVolume", exec("pactl set-sink-volume @DEFAULT_SINK@ -5%"))
hl.bind("XF86AudioRaiseVolume", exec("pactl set-sink-volume @DEFAULT_SINK@ +5%"))

-- Screenshots: to a file, or to the clipboard with CTRL
local file = "~/Pictures/screenshot_$(date +%Y%m%d_%H%M%S).png"
local window = [==[-g "$(hyprctl activewindow -j | jq -r '"\(.at[0]),\(.at[1]) \(.size[0])x\(.size[1])"')"]==]
local region = [[-g "$(slurp)"]]
hl.bind("Print", exec("grim " .. file))
hl.bind("SUPER + Print", exec("grim " .. window .. " " .. file))
hl.bind("SHIFT + Print", exec("grim " .. region .. " " .. file))
hl.bind("CTRL + Print", exec("grim - | wl-copy"))
hl.bind("CTRL + SUPER + Print", exec("grim " .. window .. " - | wl-copy"))
hl.bind("CTRL + SHIFT + Print", exec("grim " .. region .. " - | wl-copy"))

-- System submap: one key, then back to normal
hl.bind("SUPER + 0", dsp.submap("system"))
hl.define_submap("system", function()
  local function once(key, action)
    hl.bind(key, action)
    hl.bind(key, dsp.submap("reset"))
  end
  once("E", dsp.exit())
  once("L", exec("hyprlock"))
  once("S", exec("systemctl suspend"))
  once("H", exec("systemctl hibernate"))
  once("R", exec("systemctl reboot"))
  once("SHIFT + S", exec("systemctl poweroff"))
  hl.bind("Return", dsp.submap("reset"))
  hl.bind("Escape", dsp.submap("reset"))
end)
