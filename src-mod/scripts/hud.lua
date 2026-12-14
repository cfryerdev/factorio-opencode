-- Top-left HUD: the mod button, the status chip and the notification stack.

local mod_gui = require("mod-gui")
local U = require("scripts.util")

local H = {}

local function tooltip_for(d, status)
  if status == "offline" then
    if d.udp_error then
      return "opencode: setup needed.\nClick to see what's left to do."
    end
    return "opencode: not connected.\nOpen opencode (with the Factorio plugin) on this PC.\nClick for setup help."
  end
  local lines = { "opencode — " .. U.status_text[status] }
  for _, s in pairs(d.sessions) do
    lines[#lines + 1] = "• " .. U.plain(s.title or s.id) .. ": " .. (U.status_text[s.status or "idle"] or s.status or "")
  end
  lines[#lines + 1] = "Click or Alt+O to open."
  return table.concat(lines, "\n")
end

local function ensure_button(player)
  local flow = mod_gui.get_button_flow(player)
  local btn = flow.oc_toggle
  if not (btn and btn.valid) then
    btn = flow.add {
      type = "sprite-button",
      name = "oc_toggle",
      style = mod_gui.button_style,
      sprite = "opencode-icon-idle",
      tags = { oc = "toggle" },
    }
  end
  return btn
end

local function chip_lines(d, status)
  if status == "offline" then
    if d.udp_error then
      return "Setup needed", "Click the button to finish setup"
    end
    return "opencode not connected", "Open opencode with the Factorio plugin"
  end
  if d.bridge and d.bridge.opencode_state == "missing" then
    return "opencode isn't installed", "Click the button for setup help"
  end
  if d.bridge and d.bridge.opencode_ok == false then
    return "opencode not reachable", U.truncate(U.plain(d.bridge.opencode_msg or ""), 48)
  end
  local s = U.active_session(d)
  if not s then
    local n = #d.sessions
    if n == 0 then return "No sessions", "Open the panel to start one" end
    return n .. " sessions", U.status_text[status]
  end
  return U.plain(s.title or "session") .. " · " .. (U.status_text[s.status or "idle"] or ""),
    U.truncate(U.plain(s.detail or s.dir or ""), 52)
end

local function add_button(parent, caption, style, tags, tooltip)
  local b = parent.add { type = "button", caption = caption, style = style, tags = tags, tooltip = tooltip }
  b.style.minimal_width = 0
  b.style.horizontally_squashable = true
  return b
end

local function render_pending_toast(parent, d, item)
  local f = parent.add { type = "frame", direction = "vertical", style = mod_gui.frame_style }
  f.style.maximal_width = 420
  f.style.minimal_width = 360
  local head = f.add { type = "flow", direction = "horizontal" }
  head.style.vertical_align = "center"
  local title = head.add { type = "label", caption = "opencode needs your input", style = "bold_label" }
  title.style.font_color = U.colors.accent
  local pusher = head.add { type = "empty-widget" }
  pusher.style.horizontally_stretchable = true
  head.add {
    type = "sprite-button", style = "frame_action_button", sprite = "utility/close",
    tooltip = "Hide (still waiting in the panel)", tags = { oc = "toast_hide", id = item.id },
  }

  local body = f.add { type = "frame", direction = "vertical", style = "inside_shallow_frame_with_padding" }
  body.style.horizontally_stretchable = true
  local who = body.add { type = "label", caption = U.plain(U.session_title(d, item.sid)) }
  who.style.font_color = U.colors.grey
  who.style.font = "default-small"
  if item.kind == "perm" then
    local l = body.add { type = "label", caption = "Wants to: " .. U.plain(item.action or "run a tool") }
    l.style.single_line = false
    l.style.maximal_width = 380
    for i, r in ipairs(item.resources or {}) do
      if i > 3 then break end
      local rl = body.add { type = "label", caption = U.truncate(U.plain(r), 120) }
      rl.style.font_color = { r = 0.62, g = 0.89, b = 0.62 }
      rl.style.single_line = false
      rl.style.maximal_width = 380
    end
    local row = f.add { type = "flow", direction = "horizontal" }
    row.style.horizontal_spacing = 6
    add_button(row, "Deny", "red_button", { oc = "perm", sid = item.sid, id = item.id, decision = "reject" })
    add_button(row, "Details", "button", { oc = "open_dialog", id = item.id })
    local p2 = row.add { type = "empty-widget" }
    p2.style.horizontally_stretchable = true
    add_button(row, "Always", "button", { oc = "perm", sid = item.sid, id = item.id, decision = "always" },
      "Allow and don't ask again for this kind of request")
    add_button(row, "Allow once", "green_button", { oc = "perm", sid = item.sid, id = item.id, decision = "once" })
  else
    local l = body.add { type = "label", caption = U.plain(item.title or "opencode has a question") }
    l.style.single_line = false
    l.style.maximal_width = 380
    local row = f.add { type = "flow", direction = "horizontal" }
    local p2 = row.add { type = "empty-widget" }
    p2.style.horizontally_stretchable = true
    add_button(row, "Answer", "green_button", { oc = "open_dialog", id = item.id })
  end
  local hint = f.add { type = "label", caption = "Alt+Shift+Y allow · Alt+Shift+N deny · Alt+O panel" }
  hint.style.font = "default-small"
  hint.style.font_color = U.colors.grey
end

local function render_toast(parent, d, t)
  local f = parent.add { type = "frame", direction = "vertical", style = mod_gui.frame_style }
  f.style.maximal_width = 420
  f.style.minimal_width = 320
  local head = f.add { type = "flow", direction = "horizontal" }
  head.style.vertical_align = "center"
  local title = head.add { type = "label", caption = U.plain(t.title or "opencode"), style = "bold_label" }
  title.style.font_color = (t.kind == "error" and U.colors.red) or (t.kind == "done" and U.colors.green) or U.colors.title
  local pusher = head.add { type = "empty-widget" }
  pusher.style.horizontally_stretchable = true
  head.add { type = "sprite-button", style = "frame_action_button", sprite = "utility/close", tags = { oc = "toast_close", id = t.id } }
  if t.body and t.body ~= "" then
    local l = f.add { type = "label", caption = U.plain(t.body) }
    l.style.single_line = false
    l.style.maximal_width = 400
  end
  if t.rows then
    local list = f.add { type = "frame", direction = "vertical", style = "inside_shallow_frame_with_padding" }
    list.style.horizontally_stretchable = true
    for _, r in ipairs(t.rows) do
      local row = list.add { type = "flow", direction = "horizontal" }
      row.style.vertical_align = "center"
      local col = row.add { type = "flow", direction = "vertical" }
      col.style.vertical_spacing = 0
      local a = col.add { type = "label", caption = U.plain(r.title or ""), style = "bold_label" }
      a.style.font_color = U.status_color[r.status or "idle"] or U.colors.grey
      local b = col.add { type = "label", caption = U.truncate(U.plain(r.line or ""), 60) }
      b.style.font = "default-small"
      local p = row.add { type = "empty-widget" }
      p.style.horizontally_stretchable = true
      add_button(row, "Open", "button", { oc = "open_session", sid = r.sid })
    end
  end
  if t.sid and not t.rows then
    local row = f.add { type = "flow", direction = "horizontal" }
    local p = row.add { type = "empty-widget" }
    p.style.horizontally_stretchable = true
    add_button(row, "Open", "button", { oc = "open_session", sid = t.sid })
  end
end

function H.refresh(player)
  local d = U.pdata(player)
  local status = U.overall_status(d)

  local btn = ensure_button(player)
  btn.sprite = "opencode-icon-" .. status
  btn.number = (U.pending_count(d) > 0) and U.pending_count(d) or nil
  btn.tooltip = tooltip_for(d, status)

  local left = mod_gui.get_frame_flow(player)
  local root = left.oc_left
  if root and root.valid then root.destroy() end
  root = left.add { type = "flow", name = "oc_left", direction = "vertical" }
  root.style.vertical_spacing = 6

  if U.setting(player, "opencode-show-chip") then
    local chip = root.add { type = "frame", name = "oc_chip", direction = "vertical", style = mod_gui.frame_style }
    chip.style.minimal_width = 260
    chip.style.maximal_width = 420
    local top = chip.add { type = "flow", direction = "horizontal" }
    top.style.vertical_align = "center"
    local name = top.add { type = "label", caption = "opencode", style = "bold_label" }
    name.style.font_color = U.colors.title
    local p = top.add { type = "empty-widget" }
    p.style.horizontally_stretchable = true
    local st = top.add { type = "label", caption = "[font=default-bold]" .. U.status_text[status] .. "[/font]" }
    st.style.font_color = U.status_color[status]
    local a, b = chip_lines(d, status)
    local l1 = chip.add { type = "label", caption = a }
    l1.style.maximal_width = 400
    local l2 = chip.add { type = "label", caption = b }
    l2.style.font = "default-small"
    l2.style.font_color = U.colors.grey
    l2.style.maximal_width = 400
    if status == "working" then
      local bar = chip.add { type = "progressbar", value = ((game.tick % 120) / 120) }
      bar.style.horizontally_stretchable = true
      bar.style.color = U.colors.accent
    end
  end

  -- Requests that need you (one per pending item), newest last.
  for _, item in ipairs(d.pending) do
    if not d.dismissed[item.id] then render_pending_toast(root, d, item) end
  end
  for _, t in ipairs(d.toasts) do render_toast(root, d, t) end
end

function H.push_toast(player, t)
  local d = U.pdata(player)
  d.toast_seq = d.toast_seq + 1
  t.id = "t" .. d.toast_seq
  local secs = U.setting(player, "opencode-toast-seconds") or 12
  if secs > 0 then t.expires = game.tick + secs * 60 end
  table.insert(d.toasts, t)
  while #d.toasts > 4 do table.remove(d.toasts, 1) end
end

function H.close_toast(player, id)
  local d = U.pdata(player)
  for i, t in ipairs(d.toasts) do
    if t.id == id then table.remove(d.toasts, i) return end
  end
end

-- Returns true when something expired (caller refreshes).
function H.expire(player)
  local d = U.pdata(player)
  local changed = false
  for i = #d.toasts, 1, -1 do
    local t = d.toasts[i]
    if t.expires and game.tick >= t.expires then
      table.remove(d.toasts, i)
      changed = true
    end
  end
  return changed
end

return H
