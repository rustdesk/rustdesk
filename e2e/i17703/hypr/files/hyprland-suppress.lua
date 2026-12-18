-- #17703 e2e: the rule from Hyprland's example config (and Omarchy).
hl.monitor({ output = "Virtual-1", mode = "1600x1000@60", position = "0x0", scale = "1" })
hl.config({
    input = { follow_mouse = 0 },
    cursor = { no_hardware_cursors = 1 },
    misc = { disable_hyprland_logo = true, disable_splash_rendering = true },
})
hl.on("hyprland.start", function()
    hl.exec_cmd("/usr/local/bin/e2e-session-start")
end)
hl.window_rule({
    name  = "suppress-maximize-events",
    match = { class = ".*" },
    suppress_event = "maximize",
})
