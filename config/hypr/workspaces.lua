local progs = require("programs")
local M = {}

-- Monitor names — keep workspace assignments below readable and portable
M.monitor_left   = "DP-4"
M.monitor_center = "HDMI-A-1"
M.monitor_right  = "DP-3"

-- Numbers row layout (left → right): ` 1 2 3 4 5 6 7 8 9 0 - =
-- Workspace IDs match physical keyboard position so waybar order is consistent
M.ws_terminal = "1"   -- ` — terminal
M.ws_browser  = "2"   -- 1 — browser
M.ws_code     = "3"   -- 2 — code editor
M.ws_devops   = "4"   -- 3 — devops
M.ws_files    = "5"   -- 4 — file manager
M.ws_media    = "6"   -- 5 — multimedia
M.ws_chat     = "7"   -- 6 — discord / telegram
M.ws_teams    = "8"   -- 7 — teams (ferdium)
M.ws_utility  = "9"   -- 8 — utility
M.ws_settings = "10"  -- 9 — system settings
M.ws_flex1    = "11"  -- 0 — flexible
M.ws_flex2    = "12"  -- - — flexible
M.ws_flex3    = "13"  -- = — flexible

hl.workspace_rule({ workspace = M.ws_terminal, monitor = M.monitor_center })
hl.workspace_rule({ workspace = M.ws_browser,  monitor = M.monitor_left })
hl.workspace_rule({ workspace = M.ws_flex1,    monitor = M.monitor_left })
hl.workspace_rule({ workspace = M.ws_code,     monitor = M.monitor_center })
hl.workspace_rule({ workspace = M.ws_devops,   monitor = M.monitor_center })
hl.workspace_rule({ workspace = M.ws_files,    monitor = M.monitor_center })
hl.workspace_rule({ workspace = M.ws_media,    monitor = M.monitor_right })
hl.workspace_rule({ workspace = M.ws_chat,     monitor = M.monitor_right, layout = "lua:chat" })
hl.workspace_rule({ workspace = M.ws_teams,    monitor = M.monitor_right })
hl.workspace_rule({ workspace = M.ws_utility,  monitor = M.monitor_right })
hl.workspace_rule({ workspace = M.ws_settings, monitor = M.monitor_right })

-- Open default app when an empty workspace is focused
local default_apps = {
    [M.ws_terminal] = "alacritty",
    [M.ws_browser]  = progs.browser_work,
    [M.ws_flex1]    = progs.browser_personal,
    [M.ws_code]     = "~/.config/hypr/scripts/code-workspace.sh",
    [M.ws_devops]   = "freelens",
    [M.ws_files]    = "thunar",
    [M.ws_media]    = "spotify",
    [M.ws_chat]     = "AyuGram",
    [M.ws_teams]    = "ferdium",
    [M.ws_utility]  = "obsidian",
    [M.ws_settings] = "pavucontrol",
}

local launch_grace = 10  -- seconds an app gets to map its window
local launched_at = {}

local function open_default_app(ws)
    local cmd = ws and default_apps[ws.name]
    if not cmd or not ws.is_empty then return end
    if os.time() - (launched_at[ws.name] or 0) < launch_grace then return end
    launched_at[ws.name] = os.time()
    hl.exec_cmd(cmd, { workspace = ws.name })
end

hl.on("workspace.active", open_default_app)

hl.on("hyprland.start", function()
    for _, monitor in ipairs(hl.get_monitors()) do
        open_default_app(monitor.active_workspace)
    end
end)

return M
