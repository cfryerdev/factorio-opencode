-- First-run setup window.
--
-- A mod from the portal can't install or start programs, so opencode and the
-- companion app have to be set up outside the game once. This window explains
-- the three steps and checks each one live:
--   1. opencode installed                 (proved once step 2 answers)
--   2. opencode-factorio plugin running   (we hear its heartbeat)
--   3. UDP launch option on               (a working connection proves it)

local U = require("scripts.util")

local S = {}

local FACTORIO_PORT = 34321

local function udp_ok(d) return d.udp_error == nil end

-- "ok" | "missing" | "starting" | "error" | nil (unknown: companion not connected)
function S.opencode_state(d)
  if not U.connected(d) then return nil end
  local b = d.bridge or {}
  if b.opencode_state then return b.opencode_state end
  if b.opencode_ok then return "ok" end
  return "starting"
end

local function key(d)
  return tostring(udp_ok(d)) .. tostring(U.connected(d)) .. tostring(S.opencode_state(d)) .. tostring(d.bridge and d.bridge.opencode_msg)
end

function S.ready(d)
  return udp_ok(d) and U.connected(d) and S.opencode_state(d) == "ok"
end

function S.is_open(player)
  local f = player.gui.screen.oc_setup
  return f and f.valid
end

-- Factorio can't open a browser or write to the clipboard from a mod, so
-- commands go in text boxes the player can select and copy.
local function copy_box(parent, text)
  local tf = parent.add { type = "textfield", text = text, tooltip = "Click it, then Ctrl+A and Ctrl+C to copy" }
  tf.style.horizontally_stretchable = true
  tf.style.maximal_width = 0
  return tf
end

local function para(parent, text, grey)
  local l = parent.add { type = "label", caption = text }
  l.style.single_line = false
  l.style.maximal_width = 560
  if grey then l.style.font_color = U.colors.grey end
  return l
end

-- state: "ok" | "todo" | "wait" | "unknown"
local function step(parent, n, title, state, status_text)
  local f = parent.add { type = "frame", direction = "vertical", style = "inside_shallow_frame_with_padding" }
  f.style.horizontally_stretchable = true
  local head = f.add { type = "flow", direction = "horizontal" }
  head.style.vertical_align = "center"
  head.style.horizontal_spacing = 8
  local icon = (state == "ok" and "utility/check_mark") or (state == "todo" and "utility/warning_icon") or nil
  if icon then
    head.add { type = "sprite", sprite = icon, resize_to_sprite = false }.style.size = 20
  else
    local spacer = head.add { type = "empty-widget" }
    spacer.style.width = 20
  end
  local t = head.add { type = "label", caption = n .. ". " .. title, style = "bold_label" }
  t.style.font = "default-large-semibold"
  local p = head.add { type = "empty-widget" }
  p.style.horizontally_stretchable = true
  local st = head.add { type = "label", caption = status_text }
  st.style.font_color = (state == "ok" and U.colors.green) or (state == "todo" and U.colors.accent) or U.colors.grey
  local body = f.add { type = "flow", direction = "vertical" }
  body.style.vertical_spacing = 6
  body.style.left_padding = 28
  body.visible = state ~= "ok"
  return body
end

function S.render(player)
  local d = U.pdata(player)
  local screen = player.gui.screen
  local loc
  if screen.oc_setup and screen.oc_setup.valid then
    loc = screen.oc_setup.location
    screen.oc_setup.destroy()
  end
  local f = screen.add { type = "frame", name = "oc_setup", direction = "vertical" }
  f.style.width = 680

  local bar = f.add { type = "flow", direction = "horizontal" }
  bar.drag_target = f
  bar.style.horizontal_spacing = 8
  bar.style.vertical_align = "center"
  bar.add { type = "sprite", sprite = "opencode-icon-idle", resize_to_sprite = false, ignored_by_interaction = true }.style.size = 24
  bar.add { type = "label", caption = "Set up opencode", style = "frame_title", ignored_by_interaction = true }
  local drag = bar.add { type = "empty-widget", style = "draggable_space_header" }
  drag.drag_target = f
  drag.style.height = 24
  drag.style.horizontally_stretchable = true
  bar.add { type = "sprite-button", style = "frame_action_button", sprite = "utility/close", tooltip = "Close", tags = { oc = "setup_close" } }

  local inner = f.add { type = "frame", direction = "vertical", style = "inside_shallow_frame_with_padding" }
  inner.style.horizontally_stretchable = true
  local wrap = inner.add { type = "flow", direction = "vertical" }
  wrap.style.vertical_spacing = 10

  local ready = S.ready(d)
  if ready then
    local l = wrap.add { type = "label", caption = "You're all set!", style = "bold_label" }
    l.style.font = "default-large-bold"
    l.style.font_color = U.colors.green
    para(wrap, "opencode is connected. Press Alt+O any time to open the panel, start a session in one of your project folders and keep playing while it works.")
  else
    para(wrap, "This mod lets you use opencode on your own projects while you play. opencode runs on your computer, outside the game, and Factorio doesn't let mods install programs, so there's a one-time setup of about two minutes. This window checks each step for you.")
  end

  -- 1. opencode
  local ocs = S.opencode_state(d)
  local s1, t1
  if ocs == "ok" then s1, t1 = "ok", "Found"
  elseif ocs == "missing" then s1, t1 = "todo", "Not installed"
  elseif ocs == "starting" then s1, t1 = "wait", "Starting…"
  elseif ocs == "error" then s1, t1 = "todo", "Problem"
  else s1, t1 = "unknown", "Confirmed by step 2" end
  local b1 = step(wrap, 1, "Install opencode", s1, t1)
  if ocs == "missing" then
    para(b1, "The standalone companion app is running but couldn't find opencode on this PC.")
  elseif ocs == "error" then
    para(b1, U.plain((d.bridge and d.bridge.opencode_msg) or "opencode didn't start."))
  end
  para(b1, "opencode is a free AI coding agent that runs in your terminal. Install it (see opencode.ai for other ways):", true)
  copy_box(b1, "npm install -g opencode-ai")
  para(b1, "Then sign in to your AI provider once:", true)
  copy_box(b1, "opencode auth login")

  -- 2. companion
  local s2, t2
  if U.connected(d) then s2, t2 = "ok", "Connected"
  elseif not udp_ok(d) then s2, t2 = "unknown", "Checked once step 3 is done"
  else s2, t2 = "todo", "Not found" end
  local b2 = step(wrap, 2, "Add the Factorio plugin to opencode", s2, t2)
  para(b2, "Install it once:", true)
  copy_box(b2, "opencode plugin add opencode-factorio")
  para(b2, "Then open opencode as usual (run  opencode  in one of your project folders) and keep it open while you play. The game connects to it by itself.", true)
  local alt = b2.add { type = "label", caption = "Prefer not to use the plugin? Run the standalone app instead (needs Node.js):  npx opencode-factorio" }
  alt.style.single_line = false
  alt.style.maximal_width = 560
  alt.style.font = "default-small"
  alt.style.font_color = U.colors.grey

  -- 3. launch option
  -- Only a working connection proves it's on; an error proves it's off.
  local s3, t3
  if U.connected(d) then s3, t3 = "ok", "On"
  elseif not udp_ok(d) then s3, t3 = "todo", "Off"
  else s3, t3 = "unknown", "Not confirmed yet" end
  local b3 = step(wrap, 3, "Let Factorio talk to the companion app", s3, t3)
  if s3 == "unknown" then
    para(b3, "If opencode is open with the plugin but step 2 still says Not found, this launch option is probably missing.")
  end
  para(b3, "Add this launch option, then restart Factorio. It only lets the game talk to programs on your own PC.", true)
  copy_box(b3, "--enable-lua-udp " .. FACTORIO_PORT)
  para(b3, "Steam: right-click Factorio in your Library → Properties → Launch options. Without Steam: add it to the command or shortcut that starts Factorio.", true)

  local foot = f.add { type = "flow", direction = "horizontal", style = "dialog_buttons_horizontal_flow" }
  if ready then
    foot.add { type = "button", caption = "Close", style = "back_button", tags = { oc = "setup_close" } }
  else
    foot.add { type = "button", caption = "Don't show again", style = "back_button", tags = { oc = "setup_hide" }, tooltip = "You can open this again from the opencode button" }
  end
  local p = foot.add { type = "empty-widget", style = "draggable_space" }
  p.style.horizontally_stretchable = true
  p.style.height = 32
  p.drag_target = f
  if ready then
    foot.add { type = "button", caption = "Open opencode", style = "confirm_button", tags = { oc = "setup_open_panel" } }
  else
    foot.add { type = "button", caption = "Check again", style = "confirm_button", tags = { oc = "setup_check" } }
  end

  if loc then f.location = loc else f.force_auto_center() end
  d.setup_key = key(d)
end

function S.open(player)
  S.render(player)
  player.opened = player.gui.screen.oc_setup
end

function S.close(player)
  local f = player.gui.screen.oc_setup
  if f and f.valid then f.destroy() end
end

-- Re-draw only when something it shows changed.
function S.refresh(player)
  if not S.is_open(player) then return end
  local d = U.pdata(player)
  if key(d) == d.setup_key then return end
  S.render(player)
end

return S
