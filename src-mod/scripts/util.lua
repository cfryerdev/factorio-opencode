-- Shared helpers and per-player state.
--
-- storage only holds a display cache of what the bridge last sent, plus GUI
-- element references. The bridge app owns the real state (sessions, folders,
-- drafts, layout) in its own state.json, and resends all of it whenever the
-- game connects, so nothing about your work depends on which save is loaded.

local U = {}

U.PROTOCOL = 1
U.HB_TIMEOUT = 60 * 7 -- ticks without a heartbeat before we call the bridge offline

U.colors = {
  accent = { r = 1, g = 0.62, b = 0.11 },
  green = { r = 0.37, g = 0.71, b = 0.39 },
  red = { r = 0.95, g = 0.35, b = 0.33 },
  blue = { r = 0.56, g = 0.76, b = 1 },
  grey = { r = 0.68, g = 0.66, b = 0.63 },
  title = { r = 1, g = 0.9, b = 0.75 },
  user = { r = 0.92, g = 0.9, b = 0.86 },
}

U.status_color = {
  idle = U.colors.grey,
  working = U.colors.accent,
  input = U.colors.accent,
  done = U.colors.green,
  error = U.colors.red,
  missing = U.colors.red,
  offline = U.colors.grey,
}

U.status_text = {
  idle = "Idle",
  working = "Working",
  input = "Needs input",
  done = "Done",
  error = "Error",
  missing = "Session gone",
  offline = "Offline",
}

local function new_pdata()
  return {
    last_hb = nil,
    bridge = {},
    sessions = {},
    pending = {},
    seen_pending = {},
    active = nil,
    ui = { panel_open = false, tab = 1, console_pinned = false },
    view = nil,
    recent = {},
    default_dir = nil,
    toasts = {},
    toast_seq = 0,
    dismissed = {},
    dir_listing = nil,
    ns = nil, -- new-session dialog state
    dialog = nil, -- { kind = "perm"|"form", id = ... }
    form_answers = {},
    draft_dirty = false,
    paused_by_us = false,
    udp_error = nil,
    refs = {},
  }
end

function U.pdata(player)
  storage.players = storage.players or {}
  local d = storage.players[player.index]
  if not d then
    d = new_pdata()
    storage.players[player.index] = d
  end
  -- fill keys added in later versions
  for k, v in pairs(new_pdata()) do
    if d[k] == nil then d[k] = v end
  end
  return d
end

function U.setting(player, name)
  local s = settings.get_player_settings(player)[name]
  return s and s.value
end

function U.connected(d)
  return d.last_hb ~= nil and (game.tick - d.last_hb) < U.HB_TIMEOUT
end

function U.find_session(d, sid)
  for _, s in pairs(d.sessions or {}) do
    if s.id == sid then return s end
  end
end

function U.session_title(d, sid)
  local s = U.find_session(d, sid)
  return (s and s.title) or "session"
end

function U.active_session(d)
  return d.active and U.find_session(d, d.active)
end

function U.pending_count(d)
  return #(d.pending or {})
end

-- One status for the whole HUD, most urgent first.
function U.overall_status(d)
  if not U.connected(d) then return "offline" end
  if U.pending_count(d) > 0 then return "input" end
  local has = {}
  for _, s in pairs(d.sessions or {}) do
    has[s.status or "idle"] = true
    if s.unread and s.unread > 0 and s.status == "error" then has.error_unread = true end
    if s.unread and s.unread > 0 and s.status == "done" then has.done_unread = true end
  end
  if has.working then return "working" end
  if has.error_unread then return "error" end
  if has.done_unread then return "done" end
  return "idle"
end

function U.truncate(text, n)
  text = tostring(text or "")
  if #text <= n then return text end
  return text:sub(1, n - 1) .. "…"
end

-- Rich-text safe: Factorio rich text uses [ ] tags, so escape square brackets
-- in text that comes from outside the game.
function U.plain(text)
  text = tostring(text or "")
  text = text:gsub("%[", "("):gsub("%]", ")")
  return text
end

function U.color_hex(c)
  return string.format("%d,%d,%d", math.floor(c.r * 255), math.floor(c.g * 255), math.floor(c.b * 255))
end

function U.destroy(el)
  if el and el.valid then el.destroy() end
end

return U
