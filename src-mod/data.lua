local g = "__opencode-hud__/graphics/"

local function icon_sprite(name, file)
  return { type = "sprite", name = name, filename = g .. file, size = 64, flags = { "gui-icon" } }
end

data:extend({
  icon_sprite("opencode-icon-idle", "icon-idle.png"),
  icon_sprite("opencode-icon-working", "icon-working.png"),
  icon_sprite("opencode-icon-input", "icon-input.png"),
  icon_sprite("opencode-icon-done", "icon-done.png"),
  icon_sprite("opencode-icon-error", "icon-error.png"),
  icon_sprite("opencode-icon-offline", "icon-offline.png"),

  {
    type = "custom-input",
    name = "opencode-toggle",
    key_sequence = "ALT + O",
    consuming = "none",
    order = "a",
  },
  {
    type = "custom-input",
    name = "opencode-allow",
    key_sequence = "ALT + SHIFT + Y",
    consuming = "none",
    order = "b",
  },
  {
    type = "custom-input",
    name = "opencode-deny",
    key_sequence = "ALT + SHIFT + N",
    consuming = "none",
    order = "c",
  },

  {
    type = "shortcut",
    name = "opencode-toggle",
    order = "z[opencode]",
    action = "lua",
    toggleable = true,
    associated_control_input = "opencode-toggle",
    icon = g .. "shortcut-x56.png",
    icon_size = 56,
    small_icon = g .. "shortcut-x24.png",
    small_icon_size = 24,
  },

  {
    type = "virtual-signal",
    name = "opencode-signal",
    icon = g .. "icon-input.png",
    icon_size = 64,
    subgroup = "virtual-signal",
    order = "z[opencode]",
  },
})
