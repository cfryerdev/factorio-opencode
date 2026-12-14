-- opencode HUD — runtime entry point.
--
-- The mod is a thin client. The bridge app (see /bridge in the download)
-- talks to opencode and owns all state; it sends snapshots here over UDP and
-- the mod draws them. User actions go back to the bridge the same way.

local U = require("scripts.util")
local N = require("scripts.net")
local H = require("scripts.hud")
local P = require("scripts.panel")
local D = require("scripts.dialogs")
local S = require("scripts.setup")

------------------------------------------------------------------------------
-- helpers
------------------------------------------------------------------------------

local function send(player, msg) return N.send(player, msg) end

-- Sent every 2 seconds. The bridge uses it to notice the game (re)starting or a
-- different save being loaded, and answers with a full snapshot of your work.
local function ping(player)
  if not storage.map_id then
    local ok, seed = pcall(function() return game.surfaces[1].map_gen_settings.seed end)
    storage.map_id = tostring(ok and seed or 0) .. "-" .. game.tick
  end
  local d = U.pdata(player)
  d.pings_unanswered = (d.pings_unanswered or 0) + 1
  send(player, { t = "ping", proto = U.PROTOCOL, map = storage.map_id, tick = game.tick })
end

local function setup_hidden(player)
  return U.setting(player, "opencode-setup-hidden") == true
end

-- Show the setup window on its own at most once per connection attempt,
-- and never after "Don't show again".
local function maybe_auto_setup(player)
  local d = U.pdata(player)
  if setup_hidden(player) or S.is_open(player) or d.setup_auto_shown then return end
  local missing_opencode = U.connected(d) and S.opencode_state(d) == "missing"
  local nothing_answers = not U.connected(d) and (d.pings_unanswered or 0) >= 4
  if missing_opencode or nothing_answers then
    d.setup_auto_shown = true
    S.open(player)
  end
end

-- Folder listings can come back out of order (each one also asks opencode for
-- the folder's sessions), so number them and only accept the newest.
local function list_dir(player, path)
  local d = U.pdata(player)
  d.ls_req = (d.ls_req or 0) + 1
  send(player, { t = "ls", path = path, req = d.ls_req })
end

local function find_named(el, name)
  if not (el and el.valid) then return nil end
  if el.name == name then return el end
  for _, c in pairs(el.children) do
    local r = find_named(c, name)
    if r then return r end
  end
end

local function send_ui(player)
  local d = U.pdata(player)
  send(player, { t = "ui", ui = d.ui })
end

local function refresh_all(player)
  H.refresh(player)
  if P.is_open(player) then
    P.refresh_sessions(player)
    P.refresh_view(player)
  else
    P.refresh_console(player)
  end
end

local function chat(player, text)
  if U.setting(player, "opencode-chat-messages") then
    player.print("[color=255,180,74][opencode][/color] " .. text)
  end
end

local function sound(player, path)
  if U.setting(player, "opencode-sound") then
    pcall(player.play_sound, { path = path })
  end
end

local ALERT_ICON = { type = "virtual", name = "opencode-signal" }

local function update_alert(player)
  local d = U.pdata(player)
  pcall(player.remove_alert, { type = defines.alert_type.custom, icon = ALERT_ICON })
  if U.pending_count(d) > 0 and U.setting(player, "opencode-alerts") and player.character then
    pcall(player.add_custom_alert, player.character, ALERT_ICON, "opencode needs your input", false)
  end
end

local function open_panel(player)
  local d = U.pdata(player)
  P.build(player)
  d.ui.panel_open = true
  if d.active then
    local s = U.active_session(d)
    if s and s.unread and s.unread > 0 then send(player, { t = "select", sid = d.active }) end
  end
end

local function close_panel(player)
  local d = U.pdata(player)
  P.close(player)
  d.ui.panel_open = false
end

local function toggle_panel(player)
  local d = U.pdata(player)
  if not P.is_open(player) and not S.ready(d) then
    -- nothing to show yet: explain what's missing instead of an empty panel
    if S.is_open(player) then S.close(player) else S.open(player) end
    return
  end
  if P.is_open(player) then close_panel(player) else open_panel(player) end
  send_ui(player)
  H.refresh(player)
end

local function select_session(player, sid)
  local d = U.pdata(player)
  d.active = sid
  d.load_draft = true
  local s = U.active_session(d)
  if s then s.unread = 0 end
  send(player, { t = "select", sid = sid })
  refresh_all(player)
end

local function remove_pending(d, id)
  for i, item in ipairs(d.pending) do
    if item.id == id then table.remove(d.pending, i) return item end
  end
end

------------------------------------------------------------------------------
-- messages from the bridge
------------------------------------------------------------------------------

local handlers = {}

function handlers.hb(player, msg)
  local d = U.pdata(player)
  local was = U.connected(d)
  d.last_hb = game.tick
  d.udp_error = nil
  d.pings_unanswered = 0
  d.bridge = msg.bridge or {}
  if not was then H.refresh(player) end
  if S.opencode_state(d) ~= "missing" and S.ready(d) then d.setup_auto_shown = false end
  S.refresh(player)
  maybe_auto_setup(player)
end

local function notify_new_pending(player, d, item, quiet)
  local title = U.session_title(d, item.sid)
  if item.kind == "perm" then
    chat(player, U.plain(title) .. " wants to: " .. U.plain(item.action or "") ..
      ((item.resources and item.resources[1]) and (" [color=159,227,159]" .. U.plain(U.truncate(item.resources[1], 80)) .. "[/color]") or "") ..
      "  (Alt+Shift+Y allow · Alt+Shift+N deny)")
  else
    chat(player, U.plain(title) .. " asks: " .. U.plain(U.truncate(item.title or "", 100)))
  end
  if not quiet then sound(player, "utility/new_objective") end
  if U.setting(player, "opencode-auto-dialog") and not (player.gui.screen.oc_dialog and player.gui.screen.oc_dialog.valid) then
    D.open_pending(player, item.id, true)
  end
end

function handlers.state(player, msg)
  local d = U.pdata(player)
  d.sessions = msg.sessions or {}
  d.recent = msg.recent or {}
  d.default_dir = msg.default_dir
  if msg.active ~= nil or msg.apply_ui then d.active = msg.active end

  local first = msg.apply_ui
  if first then
    d.ui = msg.ui or d.ui
    d.load_draft = true
    d.seen_pending = {}
    d.dismissed = {}
    d.toasts = {}
  end

  -- pending requests: notify for ones we haven't seen
  d.pending = msg.pending or {}
  local still = {}
  local any_new = false
  for _, item in ipairs(d.pending) do
    still[item.id] = true
    if not d.seen_pending[item.id] then
      d.seen_pending[item.id] = true
      notify_new_pending(player, d, item, any_new)
      any_new = true
    end
  end
  for id in pairs(d.seen_pending) do if not still[id] then d.seen_pending[id] = nil end end
  for id in pairs(d.dismissed) do if not still[id] then d.dismissed[id] = nil end end
  if d.dialog and not still[d.dialog.id] then D.close(player, "oc_dialog") end

  if first then
    if msg.resume and #msg.resume > 0 then
      H.push_toast(player, { kind = "resume", title = "Picked up where you left off", body = msg.resume_note, rows = msg.resume })
      chat(player, "Reconnected — restored " .. #msg.resume .. " session" .. (#msg.resume == 1 and "" or "s") .. ".")
    end
    if d.ui.panel_open and not P.is_open(player) then P.build(player) end
    if (not d.ui.panel_open) and P.is_open(player) then P.close(player) end
  end

  update_alert(player)
  refresh_all(player)
end

function handlers.view(player, msg)
  local d = U.pdata(player)
  d.view = msg
  if P.is_open(player) then
    P.refresh_sessions(player)
    P.refresh_view(player)
  else
    P.refresh_console(player)
  end
end

function handlers.toast(player, msg)
  H.push_toast(player, { kind = msg.kind or "info", title = msg.title, body = msg.body, sid = msg.sid })
  if msg.kind == "done" then
    sound(player, "utility/console_message")
    chat(player, U.plain(msg.title or "Done") .. (msg.body and (" — " .. U.plain(msg.body)) or ""))
  elseif msg.kind == "error" then
    sound(player, "utility/console_message")
    chat(player, "[color=242,89,84]" .. U.plain(msg.title or "Error") .. "[/color] " .. U.plain(msg.body or ""))
  end
  H.refresh(player)
end

function handlers.chat(player, msg)
  chat(player, U.plain(msg.text or ""))
end

function handlers.models(player, msg)
  local d = U.pdata(player)
  d.models = msg.list or {}
  if P.is_open(player) then P.refresh_models(player) end
  -- the session dialog may already be open with an empty model list
  local f = player.gui.screen.oc_newsession
  if d.ns and f and f.valid then
    d.ns.loc = f.location
    D.render_new_session(player)
  end
end

function handlers.dir(player, msg)
  local d = U.pdata(player)
  if msg.req and d.ls_req and msg.req ~= d.ls_req then return end -- an older listing
  d.dir_listing = msg
  if d.ns then
    if msg.path and not msg.error then d.ns.dir = msg.path end
    local f = player.gui.screen.oc_newsession
    if f and f.valid then d.ns.loc = f.location end
    D.render_new_session(player)
  end
end

script.on_event(defines.events.on_udp_packet_received, function(e)
  local index = e.player_index
  if not index or index == 0 then index = 1 end
  local player = game.get_player(index)
  if not player then return end
  local msg = N.decode(index, e.payload)
  if not msg or type(msg.t) ~= "string" then return end
  local h = handlers[msg.t]
  if h then h(player, msg) end
end)

------------------------------------------------------------------------------
-- GUI events
------------------------------------------------------------------------------

local clicks = {}

clicks.toggle = function(player) toggle_panel(player) end
clicks.close_main = function(player) close_panel(player); send_ui(player); H.refresh(player) end

clicks.select = function(player, tags) select_session(player, tags.sid) end

clicks.open_session = function(player, tags)
  if not P.is_open(player) then open_panel(player); send_ui(player) end
  select_session(player, tags.sid)
end

clicks.new_session = function(player)
  local d = U.pdata(player)
  D.open_new_session(player)
  list_dir(player, d.ns.dir)
end

clicks.send = function(player)
  local d = U.pdata(player)
  local input = d.refs.input
  if not (input and input.valid) then return end
  local text = input.text
  if not d.active or not text or text:match("^%s*$") then return end
  send(player, { t = "prompt", sid = d.active, text = text })
  input.text = ""
  d.draft_dirty = false
  send(player, { t = "draft", sid = d.active, text = "" })
end

clicks.abort = function(player)
  local d = U.pdata(player)
  if d.active then send(player, { t = "abort", sid = d.active }) end
end

clicks.close_session = function(player)
  local d = U.pdata(player)
  if d.active then send(player, { t = "close", sid = d.active }) end
end

clicks.unpin_console = function(player)
  local d = U.pdata(player)
  d.ui.console_pinned = false
  if d.refs.pin_box and d.refs.pin_box.valid then d.refs.pin_box.state = false end
  P.refresh_console(player)
  send_ui(player)
end

clicks.perm = function(player, tags)
  local d = U.pdata(player)
  local message
  if tags.from_dialog then
    local reason = find_named(player.gui.screen.oc_dialog, "oc_reason")
    if reason and reason.text ~= "" then message = reason.text end
  end
  send(player, { t = "perm", sid = tags.sid, rid = tags.id, decision = tags.decision, message = message })
  remove_pending(d, tags.id)
  if d.dialog and d.dialog.id == tags.id then D.close(player, "oc_dialog") end
  update_alert(player)
  refresh_all(player)
end

clicks.open_dialog = function(player, tags) D.open_pending(player, tags.id, false) end

clicks.toast_hide = function(player, tags)
  local d = U.pdata(player)
  d.dismissed[tags.id] = true
  H.refresh(player)
end

clicks.toast_close = function(player, tags)
  H.close_toast(player, tags.id)
  H.refresh(player)
end

clicks.dialog_close = function(player, tags) D.close(player, tags.name) end

clicks.setup_close = function(player) S.close(player) end
clicks.setup_check = function(player)
  ping(player)
  S.render(player)
end
clicks.setup_hide = function(player)
  player.mod_settings["opencode-setup-hidden"] = { value = true }
  S.close(player)
end
clicks.setup_open_panel = function(player)
  S.close(player)
  if not P.is_open(player) then open_panel(player); send_ui(player) end
  H.refresh(player)
end

clicks.form_submit = function(player, tags)
  local d = U.pdata(player)
  local answer = {}
  for k, v in pairs(d.form_answers or {}) do
    if type(v) == "table" then
      if next(v) ~= nil then
        local arr = {}
        for val, on in pairs(v) do if on then arr[#arr + 1] = val end end
        answer[k] = arr
      else
        answer[k] = {}
      end
    elseif v ~= "" then
      answer[k] = v
    end
  end
  send(player, { t = "form", sid = tags.sid, fid = tags.id, answer = answer })
  remove_pending(d, tags.id)
  D.close(player, "oc_dialog")
  update_alert(player)
  refresh_all(player)
end

clicks.form_cancel = function(player, tags)
  local d = U.pdata(player)
  send(player, { t = "form_cancel", sid = tags.sid, fid = tags.id })
  remove_pending(d, tags.id)
  D.close(player, "oc_dialog")
  update_alert(player)
  refresh_all(player)
end

clicks.ns_browse = function(player)
  local d = U.pdata(player)
  if d.ns then list_dir(player, d.ns.dir) end
end

clicks.ns_up = function(player)
  local d = U.pdata(player)
  if not d.ns then return end
  local parent = d.dir_listing and d.dir_listing.parent
  list_dir(player, parent or (d.ns.dir .. "/.."))
end

clicks.ns_into = function(player, tags)
  local d = U.pdata(player)
  if not d.ns then return end
  d.ns.dir = tags.dir
  list_dir(player, tags.dir)
end

clicks.ns_pick = clicks.ns_into

clicks.ns_attach = function(player, tags)
  send(player, { t = "attach", sid = tags.sid })
  D.close(player, "oc_newsession")
  if not P.is_open(player) then open_panel(player); send_ui(player) end
  H.refresh(player)
end

clicks.ns_start = function(player)
  local d = U.pdata(player)
  local ns = d.ns
  if not ns or not ns.dir or ns.dir == "" then return end
  send(player, { t = "new", dir = ns.dir, agent = ns.agent or "build", model = ns.model, make_default = ns.make_default or false })
  D.close(player, "oc_newsession")
  if not P.is_open(player) then open_panel(player); send_ui(player) end
  H.refresh(player)
end

script.on_event(defines.events.on_gui_click, function(e)
  local el = e.element
  if not (el and el.valid) then return end
  local tags = el.tags
  local action = tags and tags.oc
  if not action or not clicks[action] then return end
  local player = game.get_player(e.player_index)
  clicks[action](player, tags, e)
end)

script.on_event(defines.events.on_gui_checked_state_changed, function(e)
  local el = e.element
  if not (el and el.valid) then return end
  local tags = el.tags or {}
  local player = game.get_player(e.player_index)
  local d = U.pdata(player)
  if tags.oc == "pin_console" then
    d.ui.console_pinned = el.state
    P.refresh_console(player)
    send_ui(player)
  elseif tags.oc == "form_bool" then
    d.form_answers[tags.key] = el.state
  elseif tags.oc == "form_multi" then
    d.form_answers[tags.key] = d.form_answers[tags.key] or {}
    d.form_answers[tags.key][tags.value] = el.state or nil
  elseif tags.oc == "form_radio" then
    if el.state then
      d.form_answers[tags.key] = tags.value
      for _, sib in pairs(el.parent.children) do
        if sib ~= el and sib.type == "radiobutton" and sib.tags.key == tags.key then sib.state = false end
      end
      local tf = el.parent["oc_field_" .. tags.key]
      if tf and tf.valid then tf.text = "" end
    end
  elseif tags.oc == "ns_default" then
    if d.ns then d.ns.make_default = el.state end
  end
end)

script.on_event(defines.events.on_gui_text_changed, function(e)
  local el = e.element
  if not (el and el.valid) then return end
  local tags = el.tags or {}
  local player = game.get_player(e.player_index)
  local d = U.pdata(player)
  if tags.oc == "input" then
    d.draft_dirty = true
  elseif tags.oc == "form_text" then
    d.form_answers[tags.key] = el.text
    if el.text ~= "" then
      for _, sib in pairs(el.parent.children) do
        if sib.type == "radiobutton" then sib.state = false end
      end
    end
  elseif tags.oc == "form_num" then
    local n = tonumber(el.text)
    if n and tags.integer then n = math.floor(n) end
    d.form_answers[tags.key] = n
  elseif tags.oc == "ns_dir" then
    if d.ns then d.ns.dir = el.text end
  end
end)

script.on_event(defines.events.on_gui_confirmed, function(e)
  local el = e.element
  if not (el and el.valid) then return end
  local tags = el.tags or {}
  local player = game.get_player(e.player_index)
  if tags.oc == "input" then
    -- Shift+Enter makes a new line; plain Enter sends.
    if not e.shift then clicks.send(player) end
  elseif tags.oc == "ns_dir" then clicks.ns_browse(player) end
end)

script.on_event(defines.events.on_gui_selection_state_changed, function(e)
  local el = e.element
  if not (el and el.valid) then return end
  local tags = el.tags or {}
  local player = game.get_player(e.player_index)
  local d = U.pdata(player)
  local agent = (el.selected_index == 2) and "plan" or "build"
  if tags.oc == "agent" and d.active then
    send(player, { t = "agent", sid = d.active, agent = agent })
  elseif tags.oc == "ns_agent" and d.ns then
    d.ns.agent = agent
  elseif tags.oc == "model" and d.active then
    local key = d.model_keys and d.model_keys[el.selected_index]
    if key then send(player, { t = "model", sid = d.active, model = key }) end
  elseif tags.oc == "ns_model" and d.ns then
    local key = d.ns_model_keys and d.ns_model_keys[el.selected_index]
    d.ns.model = key or nil
  end
end)

script.on_event(defines.events.on_gui_selected_tab_changed, function(e)
  local el = e.element
  if not (el and el.valid and el.tags and el.tags.oc == "tabs") then return end
  local player = game.get_player(e.player_index)
  local d = U.pdata(player)
  d.ui.tab = el.selected_tab_index
  send_ui(player)
end)

script.on_event(defines.events.on_gui_location_changed, function(e)
  local el = e.element
  if not (el and el.valid) then return end
  local player = game.get_player(e.player_index)
  local d = U.pdata(player)
  if el.name == "oc_main" then
    d.ui.loc = el.location
    d.ui_dirty = true
  elseif el.name == "oc_console" then
    d.ui.console_loc = el.location
    d.ui_dirty = true
  elseif el.name == "oc_newsession" and d.ns then
    d.ns.loc = el.location
  end
end)

script.on_event(defines.events.on_gui_closed, function(e)
  local el = e.element
  if not (el and el.valid) then return end
  local player = game.get_player(e.player_index)
  if el.name == "oc_main" then
    close_panel(player)
    send_ui(player)
    H.refresh(player)
  elseif el.name == "oc_setup" then
    S.close(player)
  end
end)

------------------------------------------------------------------------------
-- shortcut, hotkeys
------------------------------------------------------------------------------

script.on_event(defines.events.on_lua_shortcut, function(e)
  if e.prototype_name ~= "opencode-toggle" then return end
  toggle_panel(game.get_player(e.player_index))
end)

script.on_event("opencode-toggle", function(e)
  toggle_panel(game.get_player(e.player_index))
end)

local function answer_oldest(player, decision)
  local d = U.pdata(player)
  local item = d.pending[1]
  if not item then return end
  if item.kind == "perm" then
    clicks.perm(player, { sid = item.sid, id = item.id, decision = decision })
  elseif decision ~= "reject" then
    D.open_pending(player, item.id, false)
  end
end

script.on_event("opencode-allow", function(e) answer_oldest(game.get_player(e.player_index), "once") end)
script.on_event("opencode-deny", function(e) answer_oldest(game.get_player(e.player_index), "reject") end)

------------------------------------------------------------------------------
-- lifecycle, ticks
------------------------------------------------------------------------------

local function init_player(player)
  local d = U.pdata(player)
  d.refs = {}
  -- GUI from an older version of the mod
  if player.gui.screen.oc_main then player.gui.screen.oc_main.destroy() end
  H.refresh(player)
  ping(player)
end

script.on_init(function()
  storage.players = {}
  for _, p in pairs(game.players) do init_player(p) end
end)

script.on_configuration_changed(function()
  storage.players = storage.players or {}
  for _, p in pairs(game.players) do init_player(p) end
end)

script.on_event(defines.events.on_player_created, function(e) init_player(game.get_player(e.player_index)) end)
script.on_event(defines.events.on_player_joined_game, function(e)
  local player = game.get_player(e.player_index)
  local d = U.pdata(player)
  d.last_hb = nil -- whatever we cached in the save is stale until the bridge answers
  H.refresh(player)
  ping(player)
end)

script.on_event(defines.events.on_runtime_mod_setting_changed, function(e)
  if not e.player_index then return end
  local player = game.get_player(e.player_index)
  if not player then return end
  if e.setting == "opencode-bridge-port" then ping(player) end
  H.refresh(player)
  update_alert(player)
end)

script.on_event(defines.events.on_tick, function()
  N.poll()
  for _, player in pairs(game.connected_players) do
    local d = U.pdata(player)
    if d.scroll_pending then P.flush_scroll(player) end
  end
end)

script.on_nth_tick(60, function()
  N.expire_chunks()
  for _, player in pairs(game.connected_players) do
    local d = U.pdata(player)
    local changed = H.expire(player)
    -- lost the bridge?
    local now = U.connected(d)
    if d.was_connected ~= now then
      d.was_connected = now
      changed = true
      if not now then
        -- Bridge gone: drop the display copy so saves don't carry your work around.
        d.sessions, d.pending, d.view, d.active = {}, {}, nil, nil
        update_alert(player)
        if P.is_open(player) then P.refresh_sessions(player); P.refresh_view(player) end
        P.refresh_console(player)
      end
    end
    if changed or U.overall_status(d) == "working" then H.refresh(player) end
    S.refresh(player)
    maybe_auto_setup(player)
    -- flush draft and layout to the bridge
    if d.draft_dirty and d.active and d.refs.input and d.refs.input.valid then
      send(player, { t = "draft", sid = d.active, text = d.refs.input.text })
      d.draft_dirty = false
    end
    if d.ui_dirty then
      d.ui_dirty = false
      send_ui(player)
    end
  end
end)

script.on_nth_tick(120, function()
  for _, player in pairs(game.connected_players) do ping(player) end
end)
