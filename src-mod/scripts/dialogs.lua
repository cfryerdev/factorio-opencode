-- Modal-style windows: permission request, question form, new session picker.

local U = require("scripts.util")
local P = require("scripts.panel")

local D = {}

local function find_pending(d, id)
  for _, item in ipairs(d.pending) do
    if item.id == id then return item end
  end
end
D.find_pending = find_pending

local function window(player, name, caption, width)
  local screen = player.gui.screen
  if screen[name] and screen[name].valid then screen[name].destroy() end
  local f = screen.add { type = "frame", name = name, direction = "vertical" }
  f.style.width = width or 640
  local bar = f.add { type = "flow", direction = "horizontal" }
  bar.drag_target = f
  bar.style.horizontal_spacing = 8
  bar.style.vertical_align = "center"
  bar.add { type = "sprite", sprite = "opencode-icon-input", resize_to_sprite = false, ignored_by_interaction = true }.style.size = 24
  bar.add { type = "label", caption = caption, style = "frame_title", ignored_by_interaction = true }
  local drag = bar.add { type = "empty-widget", style = "draggable_space_header" }
  drag.drag_target = f
  drag.style.height = 24
  drag.style.horizontally_stretchable = true
  bar.add { type = "sprite-button", style = "frame_action_button", sprite = "utility/close", tags = { oc = "dialog_close", name = name } }
  return f
end

local function footer(f)
  local row = f.add { type = "flow", direction = "horizontal", style = "dialog_buttons_horizontal_flow" }
  return row
end

local function spacer(row)
  local p = row.add { type = "empty-widget", style = "draggable_space" }
  p.style.horizontally_stretchable = true
  p.style.height = 32
  p.drag_target = row.parent
  return p
end

function D.close(player, name)
  local d = U.pdata(player)
  local el = player.gui.screen[name]
  if el and el.valid then el.destroy() end
  if name == "oc_dialog" then
    d.dialog = nil
    if d.paused_by_us and not game.is_multiplayer() then
      pcall(function() game.tick_paused = false end)
      d.paused_by_us = false
    end
  elseif name == "oc_newsession" then
    d.ns = nil
  end
end

-- Permission request or question, by pending id.
function D.open_pending(player, id, auto)
  local d = U.pdata(player)
  local item = find_pending(d, id)
  if not item then return end
  d.dialog = { id = id }
  if item.kind == "perm" then
    D.open_perm(player, item)
  else
    D.open_form(player, item)
  end
  if auto and U.setting(player, "opencode-pause-on-input") and not game.is_multiplayer() then
    local ok = pcall(function() game.tick_paused = true end)
    if ok then d.paused_by_us = true end
  end
end

function D.open_perm(player, item)
  local d = U.pdata(player)
  local f = window(player, "oc_dialog", "Allow this?", 640)
  local inner = f.add { type = "frame", direction = "vertical", style = "inside_shallow_frame_with_padding" }
  inner.style.horizontally_stretchable = true
  local s = U.find_session(d, item.sid)
  local t = inner.add { type = "table", column_count = 2 }
  t.style.horizontal_spacing = 16
  local function row(k, v)
    local kl = t.add { type = "label", caption = k }
    kl.style.font_color = U.colors.grey
    local vl = t.add { type = "label", caption = U.plain(v) }
    vl.style.single_line = false
    vl.style.maximal_width = 480
  end
  row("Session", (s and s.title or "session") .. ((s and s.agent) and (" · " .. s.agent) or ""))
  row("Action", item.action or "")
  if s and s.dir then row("Folder", s.dir) end
  if #(item.resources or {}) > 0 then
    local box = inner.add { type = "frame", direction = "vertical", style = "inside_deep_frame" }
    box.style.horizontally_stretchable = true
    box.style.padding = 8
    for _, r in ipairs(item.resources) do
      local l = box.add { type = "label", caption = U.plain(r) }
      l.style.single_line = false
      l.style.maximal_width = 580
      l.style.font_color = { r = 0.62, g = 0.89, b = 0.62 }
    end
  end
  if item.message and item.message ~= "" then
    local m = inner.add { type = "label", caption = "“" .. U.plain(item.message) .. "”" }
    m.style.single_line = false
    m.style.maximal_width = 580
  end
  local reason_label = inner.add { type = "label", caption = "Note to opencode if you deny (optional):" }
  reason_label.style.font = "default-small"
  reason_label.style.font_color = U.colors.grey
  local reason = inner.add { type = "textfield", name = "oc_reason" }
  reason.style.horizontally_stretchable = true
  reason.style.maximal_width = 0

  local row2 = footer(f)
  row2.add { type = "button", caption = "Deny", style = "red_back_button", tags = { oc = "perm", sid = item.sid, id = item.id, decision = "reject", from_dialog = true } }
  spacer(row2)
  row2.add { type = "button", caption = "Always allow", tags = { oc = "perm", sid = item.sid, id = item.id, decision = "always" } }
  row2.add { type = "button", caption = "Allow once", style = "confirm_button", tags = { oc = "perm", sid = item.sid, id = item.id, decision = "once" } }
  f.force_auto_center()
end

local function field_title(parent, fld)
  local l = parent.add { type = "label", caption = U.plain(fld.title or fld.key), style = "bold_label" }
  l.style.single_line = false
  l.style.maximal_width = 580
  if fld.description and fld.description ~= "" then
    local dl = parent.add { type = "label", caption = U.plain(fld.description) }
    dl.style.single_line = false
    dl.style.maximal_width = 580
    dl.style.font_color = U.colors.grey
  end
end

function D.open_form(player, item)
  local d = U.pdata(player)
  d.form_answers = {}
  local f = window(player, "oc_dialog", "opencode has a question", 660)
  local inner = f.add { type = "frame", direction = "vertical", style = "inside_shallow_frame_with_padding" }
  inner.style.horizontally_stretchable = true
  local who = inner.add { type = "label", caption = U.plain(U.session_title(d, item.sid)) }
  who.style.font = "default-small-bold"
  who.style.font_color = U.colors.accent
  local title = inner.add { type = "label", caption = U.plain(item.title or "") }
  title.style.single_line = false
  title.style.maximal_width = 600
  title.style.font = "default-large-semibold"

  for _, fld in ipairs(item.fields or {}) do
    if not fld.hidden then
      local box = inner.add { type = "flow", direction = "vertical" }
      box.style.vertical_spacing = 4
      field_title(box, fld)
      local key = fld.key
      if fld.type == "boolean" then
        d.form_answers[key] = fld.default or false
        box.add { type = "checkbox", caption = "Yes", state = fld.default or false, tags = { oc = "form_bool", key = key } }
      elseif fld.type == "multiselect" then
        d.form_answers[key] = {}
        for _, opt in ipairs(fld.options or {}) do
          box.add { type = "checkbox", caption = U.plain(opt.label or opt.value), state = false, tooltip = U.plain(opt.description or ""), tags = { oc = "form_multi", key = key, value = opt.value } }
        end
      elseif fld.type == "string" and fld.options and #fld.options > 0 then
        for i, opt in ipairs(fld.options) do
          box.add {
            type = "radiobutton",
            caption = i .. " · " .. U.plain(opt.label or opt.value),
            state = (fld.default == opt.value),
            tooltip = U.plain(opt.description or ""),
            tags = { oc = "form_radio", key = key, value = opt.value },
          }
        end
        if fld.default then d.form_answers[key] = fld.default end
        if fld.custom then
          local tf = box.add { type = "textfield", name = "oc_field_" .. key, tags = { oc = "form_text", key = key } }
          tf.style.horizontally_stretchable = true
          tf.style.maximal_width = 0
          tf.tooltip = "Or type your own answer"
        end
      elseif fld.type == "number" or fld.type == "integer" then
        local tf = box.add { type = "textfield", name = "oc_field_" .. key, numeric = true, allow_decimal = (fld.type == "number"), allow_negative = true, text = fld.default and tostring(fld.default) or "", tags = { oc = "form_num", key = key, integer = (fld.type == "integer") } }
        tf.style.width = 200
        if fld.default then d.form_answers[key] = fld.default end
      elseif fld.type == "external" then
        local l = box.add { type = "label", caption = "Open this link outside the game:" }
        l.style.font_color = U.colors.grey
        local tf = box.add { type = "textfield", text = fld.url or "" }
        tf.style.horizontally_stretchable = true
        tf.style.maximal_width = 0
      else
        local tf = box.add { type = "textfield", name = "oc_field_" .. key, text = fld.default or "", tags = { oc = "form_text", key = key } }
        tf.style.horizontally_stretchable = true
        tf.style.maximal_width = 0
        if fld.placeholder then tf.tooltip = U.plain(fld.placeholder) end
        if fld.default then d.form_answers[key] = fld.default end
      end
    end
  end

  local row = footer(f)
  row.add { type = "button", caption = "Later", style = "back_button", tags = { oc = "dialog_close", name = "oc_dialog" } }
  row.add { type = "button", caption = "Dismiss question", style = "red_button", tags = { oc = "form_cancel", sid = item.sid, id = item.id }, tooltip = "Tell opencode you won't answer" }
  spacer(row)
  row.add { type = "button", caption = "Reply", style = "confirm_button", tags = { oc = "form_submit", sid = item.sid, id = item.id } }
  f.force_auto_center()
end

------------------------------------------------------------------------------
-- New session / project folder picker
------------------------------------------------------------------------------

function D.open_new_session(player)
  local d = U.pdata(player)
  local s = U.active_session(d)
  d.ns = d.ns or {
    dir = (s and s.dir) or d.default_dir or "~",
    agent = "build",
    make_default = false,
  }
  D.render_new_session(player)
end

function D.render_new_session(player)
  local d = U.pdata(player)
  local ns = d.ns
  local f = window(player, "oc_newsession", "Open or start a session", 900)

  local top = f.add { type = "frame", direction = "vertical", style = "inside_shallow_frame_with_padding" }
  top.style.horizontally_stretchable = true
  top.add { type = "label", caption = "Project folder", style = "bold_label" }
  local row = top.add { type = "flow", direction = "horizontal" }
  row.style.vertical_align = "center"
  local tf = row.add { type = "textfield", name = "oc_ns_dir", text = ns.dir or "", tags = { oc = "ns_dir" } }
  tf.style.horizontally_stretchable = true
  tf.style.maximal_width = 0
  row.add { type = "button", caption = "Browse", tags = { oc = "ns_browse" }, tooltip = "List the folders here (the bridge app reads your disk)" }
  local listing = d.dir_listing
  if listing and listing.git then
    local g = top.add { type = "label", caption = "Git repo · branch " .. U.plain(listing.git) }
    g.style.font_color = U.colors.green
    g.style.font = "default-small"
  end

  local cols = f.add { type = "flow", direction = "horizontal" }
  cols.style.horizontal_spacing = 8

  -- Recent
  local rec = cols.add { type = "frame", direction = "vertical", style = "inside_deep_frame" }
  rec.style.width = 340
  rec.style.height = 300
  local rh = rec.add { type = "frame", style = "subheader_frame" }
  rh.style.horizontally_stretchable = true
  rh.add { type = "label", caption = "Recent", style = "subheader_caption_label" }
  local rl = rec.add { type = "scroll-pane", direction = "vertical" }
  rl.style.vertically_stretchable = true
  rl.style.horizontally_stretchable = true
  rl.style.padding = 4
  if #d.recent == 0 then
    local l = rl.add { type = "label", caption = "Nothing yet." }
    l.style.font_color = U.colors.grey
  end
  for _, dir in ipairs(d.recent) do
    local b = rl.add { type = "button", style = "list_box_item", caption = U.truncate(U.plain(dir), 40) .. ((dir == d.default_dir) and "  [color=255,159,27](default)[/color]" or ""), tooltip = U.plain(dir), tags = { oc = "ns_pick", dir = dir } }
    b.style.horizontally_stretchable = true
  end

  -- Browser
  local br = cols.add { type = "frame", direction = "vertical", style = "inside_deep_frame" }
  br.style.horizontally_stretchable = true
  br.style.height = 300
  local bh = br.add { type = "frame", direction = "horizontal", style = "subheader_frame" }
  bh.style.horizontally_stretchable = true
  bh.add { type = "button", caption = "Up", tags = { oc = "ns_up" }, tooltip = "Parent folder" }.style.height = 24
  bh.add { type = "label", caption = listing and U.truncate(U.plain(listing.path or ""), 60) or "Click Browse", style = "subheader_caption_label" }
  local bl = br.add { type = "scroll-pane", direction = "vertical" }
  bl.style.vertically_stretchable = true
  bl.style.horizontally_stretchable = true
  bl.style.padding = 4
  if listing then
    if listing.error then
      local l = bl.add { type = "label", caption = U.plain(listing.error) }
      l.style.font_color = U.colors.red
    end
    for _, e in ipairs(listing.entries or {}) do
      local b = bl.add {
        type = "button", style = "list_box_item",
        caption = U.plain(e.name) .. (e.git and "  [color=143,224,143]git[/color]" or ""),
        tags = { oc = "ns_into", dir = listing.path .. ((listing.path:sub(-1) == "/") and "" or "/") .. e.name },
      }
      b.style.horizontally_stretchable = true
    end
    if #(listing.entries or {}) == 0 and not listing.error then
      local l = bl.add { type = "label", caption = "No sub-folders." }
      l.style.font_color = U.colors.grey
    end
  end

  -- sessions that already exist in this folder (started here or in opencode itself)
  local ex = f.add { type = "frame", direction = "vertical", style = "inside_deep_frame" }
  ex.style.horizontally_stretchable = true
  local eh = ex.add { type = "frame", direction = "horizontal", style = "subheader_frame" }
  eh.style.horizontally_stretchable = true
  eh.add { type = "label", caption = "Sessions in this folder", style = "subheader_caption_label" }
  local el = ex.add { type = "scroll-pane", direction = "vertical" }
  el.style.maximal_height = 170
  el.style.horizontally_stretchable = true
  el.style.padding = 4
  local sessions = listing and listing.sessions or {}
  if not listing then
    local l = el.add { type = "label", caption = "Pick a folder to see its sessions." }
    l.style.font_color = U.colors.grey
  elseif #sessions == 0 then
    local l = el.add { type = "label", caption = "No opencode sessions in this folder yet." }
    l.style.font_color = U.colors.grey
  end
  for _, s in ipairs(sessions) do
    local row = el.add { type = "flow", direction = "horizontal" }
    row.style.vertical_align = "center"
    row.style.horizontally_stretchable = true
    local t = row.add { type = "label", caption = U.truncate(U.plain(s.title or s.id), 70) }
    t.style.font = "default-semibold"
    local w = row.add { type = "label", caption = U.plain(s.when or "") }
    w.style.font_color = U.colors.grey
    w.style.left_margin = 8
    local p = row.add { type = "empty-widget" }
    p.style.horizontally_stretchable = true
    if s.open then
      local o = row.add { type = "label", caption = "already open" }
      o.style.font_color = U.colors.green
      o.style.right_margin = 8
    end
    row.add { type = "button", caption = s.open and "Show" or "Open", tags = { oc = "ns_attach", sid = s.id }, tooltip = "Continue this session in the game" }
  end

  local opts = f.add { type = "frame", direction = "horizontal", style = "inside_shallow_frame_with_padding" }
  opts.style.horizontally_stretchable = true
  opts.add { type = "label", caption = "Agent" }
  opts.add { type = "drop-down", items = { "build", "plan" }, selected_index = (ns.agent == "plan") and 2 or 1, tags = { oc = "ns_agent" } }
  opts.add { type = "label", caption = "Model" }
  local items, keys, sel = P.model_items(d, ns.model)
  d.ns_model_keys = keys
  local mdd = opts.add { type = "drop-down", items = items, selected_index = sel, tags = { oc = "ns_model" } }
  mdd.style.width = 300
  local p = opts.add { type = "empty-widget" }
  p.style.horizontally_stretchable = true
  opts.add { type = "checkbox", caption = "Make this my default folder", state = ns.make_default or false, tags = { oc = "ns_default" } }

  local foot = footer(f)
  foot.add { type = "button", caption = "Cancel", style = "back_button", tags = { oc = "dialog_close", name = "oc_newsession" } }
  spacer(foot)
  foot.add { type = "button", caption = "Start new session", style = "confirm_button", tags = { oc = "ns_start" }, tooltip = "Start a new session in this folder" }
  if ns.loc then f.location = ns.loc else f.force_auto_center() end
end

return D
