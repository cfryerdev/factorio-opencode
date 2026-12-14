-- The main opencode window (sessions, chat, console) and the pinned console.

local U = require("scripts.util")

local P = {}

local TEXT_WIDTH = 600
local PANEL_W, PANEL_H = 1040, 720
local LEFT_W = 240
-- width of the right-hand column (frame padding and spacing taken out)
local RIGHT_W = PANEL_W - LEFT_W - 12 - 24
local SEND_W = 120
local MAX_ITEMS = 60

local tag_colors = {
  bash = U.colors.accent,
  out = U.colors.grey,
  err = U.colors.red,
  edit = U.colors.blue,
  write = U.colors.green,
  read = U.colors.blue,
  think = { r = 0.79, g = 0.66, b = 1 },
  info = U.colors.grey,
  you = U.colors.user,
}

local function titlebar(frame, caption, close_tags, extra)
  local bar = frame.add { type = "flow", direction = "horizontal" }
  bar.drag_target = frame
  bar.style.horizontal_spacing = 8
  bar.style.vertical_align = "center"
  bar.add { type = "sprite", sprite = "opencode-icon-idle", resize_to_sprite = false, ignored_by_interaction = true }.style.size = 24
  bar.add { type = "label", caption = caption, style = "frame_title", ignored_by_interaction = true }
  if extra then extra(bar) end
  local drag = bar.add { type = "empty-widget", style = "draggable_space_header", ignored_by_interaction = false }
  drag.drag_target = frame
  drag.style.height = 24
  drag.style.horizontally_stretchable = true
  drag.style.minimal_width = 24
  bar.add { type = "sprite-button", style = "frame_action_button", sprite = "utility/close", tooltip = "Close (Esc)", tags = close_tags }
  return bar
end

------------------------------------------------------------------------------
-- Main panel
------------------------------------------------------------------------------

function P.is_open(player)
  local f = player.gui.screen.oc_main
  return f and f.valid
end

function P.build(player)
  local d = U.pdata(player)
  if P.is_open(player) then return player.gui.screen.oc_main end
  local frame = player.gui.screen.add { type = "frame", name = "oc_main", direction = "vertical" }
  frame.style.width = PANEL_W
  frame.style.height = PANEL_H
  local refs = d.refs

  titlebar(frame, "opencode", { oc = "close_main" }, function(bar)
    refs.dir_btn = bar.add { type = "button", caption = "No session", tooltip = "Change project folder (starts a new session there)", tags = { oc = "new_session" } }
    refs.dir_btn.style.font = "default-small-semibold"
    refs.dir_btn.style.height = 24
    refs.dir_btn.style.padding = { 0, 8 }
  end)

  local body = frame.add { type = "flow", direction = "horizontal" }
  body.style.horizontal_spacing = 12
  body.style.vertically_stretchable = true

  -- Sessions column
  local left = body.add { type = "frame", direction = "vertical", style = "inside_deep_frame" }
  left.style.width = LEFT_W
  left.style.vertically_stretchable = true
  local lhead = left.add { type = "frame", direction = "horizontal", style = "subheader_frame" }
  lhead.style.horizontally_stretchable = true
  lhead.add { type = "label", caption = "Sessions", style = "subheader_caption_label" }
  local sl = left.add { type = "scroll-pane", direction = "vertical", vertical_scroll_policy = "auto", horizontal_scroll_policy = "never" }
  sl.style.vertically_stretchable = true
  sl.style.horizontally_stretchable = true
  sl.style.padding = 4
  refs.sessions_list = sl
  local nb = left.add { type = "button", caption = "+ Open / new session", tags = { oc = "new_session" }, tooltip = "Start a new session, or open one that already exists in a folder" }
  nb.style.horizontally_stretchable = true
  nb.style.margin = 6

  -- Right side: tabs
  local right = body.add { type = "flow", direction = "vertical" }
  right.style.horizontally_stretchable = true
  right.style.vertically_stretchable = true
  local tabs = right.add { type = "tabbed-pane", tags = { oc = "tabs" } }
  tabs.style.vertically_stretchable = true
  tabs.style.horizontally_stretchable = true
  refs.tabs = tabs

  -- Chat tab
  local chat_tab = tabs.add { type = "tab", caption = "Chat" }
  local chat = tabs.add { type = "flow", direction = "vertical" }
  chat.style.vertically_stretchable = true
  chat.style.horizontally_stretchable = true
  chat.style.vertical_spacing = 8
  tabs.add_tab(chat_tab, chat)

  local chead = chat.add { type = "frame", direction = "horizontal", style = "subheader_frame" }
  chead.style.horizontally_stretchable = true
  refs.head_title = chead.add { type = "label", caption = "", style = "subheader_caption_label" }
  refs.head_status = chead.add { type = "label", caption = "" }
  local hp = chead.add { type = "empty-widget" }
  hp.style.horizontally_stretchable = true
  refs.stop_btn = chead.add { type = "button", caption = "Stop", style = "red_button", tags = { oc = "abort" }, tooltip = "Interrupt the running agent" }
  refs.stop_btn.style.height = 26
  refs.close_session_btn = chead.add { type = "button", caption = "Close session", tags = { oc = "close_session" }, tooltip = "Remove from this list (the session stays in opencode)" }
  refs.close_session_btn.style.height = 26
  refs.close_session_btn.style.right_margin = 6

  local tframe = chat.add { type = "frame", direction = "vertical", style = "inside_deep_frame" }
  tframe.style.vertically_stretchable = true
  tframe.style.horizontally_stretchable = true
  local tr = tframe.add { type = "scroll-pane", direction = "vertical", horizontal_scroll_policy = "never" }
  tr.style.vertically_stretchable = true
  tr.style.horizontally_stretchable = true
  tr.style.padding = 10
  refs.transcript = tr

  -- composer: message box + Send, then agent and model pickers (as in the design)
  local composer = chat.add { type = "frame", direction = "vertical", style = "inside_deep_frame" }
  composer.style.horizontally_stretchable = true
  composer.style.padding = 8
  local row1 = composer.add { type = "flow", direction = "horizontal" }
  row1.style.horizontal_spacing = 8
  local input = row1.add { type = "text-box", name = "oc_input", tags = { oc = "input" }, tooltip = "Message opencode (Enter to send, Shift+Enter for a new line)" }
  input.style.width = RIGHT_W - SEND_W - 8 - 16 - 16
  input.style.height = 76
  input.word_wrap = true
  refs.input = input
  refs.send_btn = row1.add { type = "button", caption = "Send", style = "green_button", tags = { oc = "send" }, tooltip = "Send (Enter)" }
  refs.send_btn.style.width = SEND_W
  refs.send_btn.style.height = 76
  local row2 = composer.add { type = "flow", direction = "horizontal" }
  row2.style.horizontal_spacing = 8
  row2.style.vertical_align = "center"
  row2.style.top_margin = 6
  local al = row2.add { type = "label", caption = "Agent" }
  al.style.font_color = U.colors.grey
  refs.agent_dd = row2.add { type = "drop-down", items = { "build", "plan" }, selected_index = 1, tags = { oc = "agent" }, tooltip = "build makes changes, plan only reads and plans" }
  refs.agent_dd.style.width = 100
  local ml = row2.add { type = "label", caption = "Model" }
  ml.style.font_color = U.colors.grey
  ml.style.left_margin = 8
  refs.model_dd = row2.add { type = "drop-down", items = { "opencode default" }, selected_index = 1, tags = { oc = "model" }, tooltip = "Model for this session" }
  refs.model_dd.style.width = 340

  -- Console tab
  local con_tab = tabs.add { type = "tab", caption = "Console" }
  local con = tabs.add { type = "flow", direction = "vertical" }
  con.style.vertically_stretchable = true
  con.style.horizontally_stretchable = true
  tabs.add_tab(con_tab, con)
  local cbar = con.add { type = "flow", direction = "horizontal" }
  cbar.style.vertical_align = "center"
  refs.pin_box = cbar.add { type = "checkbox", caption = "Pin console over the game", state = d.ui.console_pinned or false, tags = { oc = "pin_console" } }
  local cframe = con.add { type = "frame", direction = "vertical", style = "inside_deep_frame" }
  cframe.style.vertically_stretchable = true
  cframe.style.horizontally_stretchable = true
  local cl = cframe.add { type = "scroll-pane", direction = "vertical" }
  cl.style.vertically_stretchable = true
  cl.style.horizontally_stretchable = true
  cl.style.padding = 8
  refs.console_list = cl

  tabs.selected_tab_index = d.ui.tab or 1

  if d.ui.loc then frame.location = d.ui.loc else frame.force_auto_center() end
  player.opened = frame
  player.set_shortcut_toggled("opencode-toggle", true)

  P.refresh_sessions(player)
  P.refresh_view(player)
  return frame
end

function P.close(player)
  local d = U.pdata(player)
  local f = player.gui.screen.oc_main
  if f and f.valid then
    d.ui.loc = f.location
    f.destroy()
  end
  d.refs = {}
  player.set_shortcut_toggled("opencode-toggle", false)
end

local function session_caption(d, s)
  local c = U.color_hex(U.status_color[s.status or "idle"] or U.colors.grey)
  local unread = (s.unread and s.unread > 0) and (" [color=255,159,27](" .. s.unread .. ")[/color]") or ""
  local mark = (s.id == d.active) and "▶ " or ""
  return mark .. "[color=" .. c .. "]●[/color] " .. U.truncate(U.plain(s.title or s.id), 22) .. unread
end

function P.refresh_sessions(player)
  local d = U.pdata(player)
  local refs = d.refs
  if not (refs.sessions_list and refs.sessions_list.valid) then return end
  local sl = refs.sessions_list
  sl.clear()
  if #d.sessions == 0 then
    local l = sl.add { type = "label", caption = "No sessions yet." }
    l.style.font_color = U.colors.grey
  end
  for _, s in ipairs(d.sessions) do
    local tip = U.plain(s.title or "") .. "\n" .. U.plain(s.dir or "") .. "\n" .. (U.status_text[s.status or "idle"] or "") ..
      ((s.detail and s.detail ~= "") and ("\n" .. U.plain(s.detail)) or "")
    local b = sl.add { type = "button", tooltip = tip, tags = { oc = "select", sid = s.id }, style = "list_box_item" }
    b.style.horizontally_stretchable = true
    -- Two lines (title, status) like the design. Buttons can hold child
    -- elements; if this Factorio refuses, fall back to a one-line caption.
    local ok = pcall(function()
      b.style.height = 46
      b.style.padding = { 2, 8 }
      local col = b.add { type = "flow", direction = "vertical", ignored_by_interaction = true }
      col.style.vertical_spacing = 0
      local t = col.add { type = "label", caption = "[color=" .. U.color_hex(U.status_color[s.status or "idle"] or U.colors.grey) .. "]●[/color] " .. U.truncate(U.plain(s.title or s.id), 24) ..
        ((s.unread and s.unread > 0) and (" [color=255,159,27](" .. s.unread .. ")[/color]") or ""), ignored_by_interaction = true }
      t.style.font = "default-semibold"
      local st = col.add { type = "label", caption = U.truncate((U.status_text[s.status or "idle"] or "") .. ((s.detail and s.detail ~= "") and (" · " .. U.plain(s.detail)) or ""), 34), ignored_by_interaction = true }
      st.style.font = "default-small"
      st.style.font_color = U.status_color[s.status or "idle"] or U.colors.grey
    end)
    if not ok then
      b.clear()
      b.caption = session_caption(d, s)
    end
    if s.id == d.active then pcall(function() b.toggled = true end) end
  end

  local s = U.active_session(d)
  if refs.dir_btn and refs.dir_btn.valid then
    refs.dir_btn.caption = s and U.truncate(U.plain(s.dir or ""), 48) or "Choose a project folder"
  end
  if refs.head_title and refs.head_title.valid then
    refs.head_title.caption = s and U.plain(s.title or "session") or "No session selected"
    refs.head_status.caption = s and ("· " .. (U.status_text[s.status or "idle"] or "") .. ((s.detail and s.detail ~= "") and (" — " .. U.truncate(U.plain(s.detail), 50)) or "")) or ""
    refs.head_status.style.font_color = s and (U.status_color[s.status or "idle"] or U.colors.grey) or U.colors.grey
    refs.stop_btn.visible = (s and s.status == "working") or false
    refs.close_session_btn.visible = s ~= nil
    refs.send_btn.enabled = s ~= nil and s.status ~= "missing"
    if s and refs.agent_dd.valid then
      refs.agent_dd.selected_index = (s.agent == "plan") and 2 or 1
    end
    P.refresh_models(player)
  end
end

-- Fill the model drop-down: "opencode default" first, then every model the bridge listed.
function P.model_items(d, current)
  local items, keys, sel = { "opencode default" }, { false }, 1
  for _, m in ipairs(d.models or {}) do
    items[#items + 1] = U.truncate(U.plain(m.label or m.key), 48)
    keys[#keys + 1] = m.key
    if current and m.key == current then sel = #keys end
  end
  if current and sel == 1 then
    -- the session uses a model that isn't in the list (yet)
    items[#items + 1] = U.plain(current)
    keys[#keys + 1] = current
    sel = #keys
  end
  return items, keys, sel
end

function P.refresh_models(player)
  local d = U.pdata(player)
  local dd = d.refs.model_dd
  if not (dd and dd.valid) then return end
  local s = U.active_session(d)
  local items, keys, sel = P.model_items(d, s and s.model)
  dd.items = items
  dd.selected_index = sel
  d.model_keys = keys
  dd.enabled = s ~= nil
end

local function add_card(parent)
  local f = parent.add { type = "frame", direction = "vertical", style = "inside_shallow_frame_with_padding" }
  f.style.horizontally_stretchable = true
  f.style.maximal_width = TEXT_WIDTH + 40
  return f
end

local function render_item(parent, it)
  if it.k == "user" then
    local row = parent.add { type = "flow", direction = "horizontal" }
    row.style.horizontally_stretchable = true
    local p = row.add { type = "empty-widget" }
    p.style.horizontally_stretchable = true
    local bubble = row.add { type = "frame", direction = "vertical", style = "inside_shallow_frame_with_padding" }
    bubble.style.maximal_width = math.floor(TEXT_WIDTH * 0.8)
    local l = bubble.add { type = "label", caption = U.plain(it.text) }
    l.style.single_line = false
    l.style.maximal_width = math.floor(TEXT_WIDTH * 0.8) - 24
    l.style.font_color = U.colors.user
  elseif it.k == "text" then
    local f = parent.add { type = "flow", direction = "vertical" }
    f.style.vertical_spacing = 0
    local who = f.add { type = "label", caption = "OPENCODE" .. (it.agent and (" · " .. it.agent) or "") }
    who.style.font = "default-small-bold"
    who.style.font_color = U.colors.accent
    local l = f.add { type = "label", caption = U.plain(it.text) }
    l.style.single_line = false
    l.style.maximal_width = TEXT_WIDTH
  elseif it.k == "tool" then
    local row = parent.add { type = "frame", direction = "horizontal", style = "inside_shallow_frame_with_padding" }
    row.style.horizontally_stretchable = true
    row.style.maximal_width = TEXT_WIDTH + 40
    local nm = U.plain(it.name or "tool")
    nm = nm:sub(1, 1):upper() .. nm:sub(2)
    local name = row.add { type = "label", caption = nm }
    name.style.font = "default-bold"
    name.style.width = 70
    name.style.font_color = tag_colors[it.name] or U.colors.blue
    name.style.width = 80
    local sum = row.add { type = "label", caption = U.truncate(U.plain(it.sum or ""), 90) }
    sum.style.maximal_width = TEXT_WIDTH - 140
    local p = row.add { type = "empty-widget" }
    p.style.horizontally_stretchable = true
    local st = row.add { type = "label", caption = (it.st == "run" and "running…") or (it.st == "err" and "failed") or "done" }
    st.style.font = "default-small"
    st.style.font_color = (it.st == "run" and U.colors.accent) or (it.st == "err" and U.colors.red) or U.colors.green
  elseif it.k == "err" then
    local l = parent.add { type = "label", caption = "Error: " .. U.plain(it.text) }
    l.style.single_line = false
    l.style.maximal_width = TEXT_WIDTH
    l.style.font_color = U.colors.red
  else
    local l = parent.add { type = "label", caption = U.plain(it.text) }
    l.style.single_line = false
    l.style.maximal_width = TEXT_WIDTH
    l.style.font = "default-small"
    l.style.font_color = U.colors.grey
  end
end

local function render_pending(parent, d, sid)
  for _, item in ipairs(d.pending) do
    if item.sid == sid then
      local f = add_card(parent)
      local t = f.add { type = "label", caption = (item.kind == "perm") and "Permission needed" or "Question", style = "bold_label" }
      t.style.font_color = U.colors.accent
      if item.kind == "perm" then
        local a = f.add { type = "label", caption = U.plain(item.action or "") }
        a.style.single_line = false
        a.style.maximal_width = TEXT_WIDTH
        for _, r in ipairs(item.resources or {}) do
          local rl = f.add { type = "label", caption = U.truncate(U.plain(r), 200) }
          rl.style.single_line = false
          rl.style.maximal_width = TEXT_WIDTH
          rl.style.font_color = { r = 0.62, g = 0.89, b = 0.62 }
        end
        local row = f.add { type = "flow", direction = "horizontal" }
        row.add { type = "button", caption = "Deny", style = "red_button", tags = { oc = "perm", sid = sid, id = item.id, decision = "reject" } }
        local p = row.add { type = "empty-widget" }
        p.style.horizontally_stretchable = true
        row.add { type = "button", caption = "Always allow", tags = { oc = "perm", sid = sid, id = item.id, decision = "always" } }
        row.add { type = "button", caption = "Allow once", style = "green_button", tags = { oc = "perm", sid = sid, id = item.id, decision = "once" } }
      else
        local a = f.add { type = "label", caption = U.plain(item.title or "") }
        a.style.single_line = false
        a.style.maximal_width = TEXT_WIDTH
        local row = f.add { type = "flow", direction = "horizontal" }
        local p = row.add { type = "empty-widget" }
        p.style.horizontally_stretchable = true
        row.add { type = "button", caption = "Answer…", style = "green_button", tags = { oc = "open_dialog", id = item.id } }
      end
    end
  end
end

local function console_line(parent, line)
  local c = tag_colors[line.tag] or U.colors.grey
  local l = parent.add {
    type = "label",
    caption = "[color=" .. U.color_hex(c) .. "]" .. U.plain(U.truncate(line.tag or "", 6)) .. "[/color]  " .. U.plain(line.text or ""),
  }
  l.style.single_line = false
  l.style.maximal_width = TEXT_WIDTH + 60
  l.style.font = "default-small"
  return l
end

function P.refresh_view(player)
  local d = U.pdata(player)
  local refs = d.refs
  local v = d.view
  if refs.transcript and refs.transcript.valid then
    local tr = refs.transcript
    tr.clear()
    if not d.active then
      local l = tr.add { type = "label", caption = "Pick a session on the left, or start a new one with  + New session." }
      l.style.font_color = U.colors.grey
    elseif v and v.id == d.active then
      local items = v.items or {}
      local first = math.max(1, #items - MAX_ITEMS + 1)
      if first > 1 then
        local l = tr.add { type = "label", caption = "(" .. (first - 1) .. " earlier items not shown)" }
        l.style.font_color = U.colors.grey
      end
      for i = first, #items do render_item(tr, items[i]) end
      render_pending(tr, d, d.active)
    else
      local l = tr.add { type = "label", caption = "Loading…" }
      l.style.font_color = U.colors.grey
    end
    tr.scroll_to_bottom()
  end
  if refs.console_list and refs.console_list.valid then
    local cl = refs.console_list
    cl.clear()
    for _, line in ipairs((v and v.id == d.active and v.console) or {}) do console_line(cl, line) end
    cl.scroll_to_bottom()
  end
  -- scroll_to_bottom() right after a rebuild can land before Factorio lays the
  -- content out; do it again on the next tick, once the layout exists.
  d.scroll_pending = true
  if refs.input and refs.input.valid and d.load_draft and v and v.id == d.active then
    refs.input.text = v.draft or ""
    d.load_draft = false
  end
  P.refresh_console(player)
end

------------------------------------------------------------------------------
-- Pinned console
------------------------------------------------------------------------------

-- Deferred scrolling: see refresh_view / refresh_console.
function P.flush_scroll(player)
  local d = U.pdata(player)
  local refs = d.refs or {}
  if refs.transcript and refs.transcript.valid then refs.transcript.scroll_to_bottom() end
  if refs.console_list and refs.console_list.valid then refs.console_list.scroll_to_bottom() end
  local f = player.gui.screen.oc_console
  if f and f.valid then f.inner.lines.scroll_to_bottom() end
  d.scroll_pending = nil
end

function P.refresh_console(player)
  local d = U.pdata(player)
  local screen = player.gui.screen
  local f = screen.oc_console
  if not d.ui.console_pinned then
    if f and f.valid then
      d.ui.console_loc = f.location
      f.destroy()
    end
    return
  end
  if not (f and f.valid) then
    f = screen.add { type = "frame", name = "oc_console", direction = "vertical" }
    f.style.width = 620
    titlebar(f, "Console", { oc = "unpin_console" })
    local inner = f.add { type = "frame", name = "inner", direction = "vertical", style = "inside_deep_frame" }
    local sp = inner.add { type = "scroll-pane", name = "lines", direction = "vertical" }
    sp.style.height = 230
    sp.style.horizontally_stretchable = true
    sp.style.padding = 6
    if d.ui.console_loc then
      f.location = d.ui.console_loc
    else
      f.location = { 10, math.floor(player.display_resolution.height * 0.5) }
    end
  end
  local sp = f.inner.lines
  sp.clear()
  local v = d.view
  local lines = (v and v.id == d.active and v.console) or {}
  local first = math.max(1, #lines - 30)
  if #lines == 0 then
    local l = sp.add { type = "label", caption = "No output yet." }
    l.style.font_color = U.colors.grey
  end
  for i = first, #lines do console_line(sp, lines[i]) end
  sp.scroll_to_bottom()
  d.scroll_pending = true
end

return P
