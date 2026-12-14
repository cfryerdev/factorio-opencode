-- UDP transport between the mod and the bridge app.
--
-- Factorio only allows this when started with  --enable-lua-udp <port>.
-- The game listens on that port; the bridge listens on the port in the
-- "opencode-bridge-port" setting. Both ends speak JSON. Messages larger than
-- one datagram are split into chunks framed as  C|<id>|<i>|<n>|<bytes>.

local U = require("scripts.util")

local N = {}

local CHUNK = 7000
local CHUNK_TTL = 60 * 30

function N.send(player, msg)
  local d = U.pdata(player)
  msg.p = player.index
  local ok_json, text = pcall(helpers.table_to_json, msg)
  if not ok_json or type(text) ~= "string" then return false end
  local port = U.setting(player, "opencode-bridge-port") or 34320

  local function raw(data)
    local ok, err = pcall(helpers.send_udp, port, data, player.index)
    if ok then d.udp_error = nil else d.udp_error = tostring(err) end
    return ok
  end

  if #text <= CHUNK then return raw(text) end
  storage.out_seq = (storage.out_seq or 0) + 1
  local n = math.ceil(#text / CHUNK)
  for i = 1, n do
    local part = text:sub((i - 1) * CHUNK + 1, i * CHUNK)
    if not raw("C|" .. storage.out_seq .. "|" .. i .. "|" .. n .. "|" .. part) then return false end
  end
  return true
end

-- Poll the socket. recv_udp() is a polled API: without this call no
-- on_udp_packet_received event is ever raised.
function N.poll()
  if game.is_multiplayer() then
    for _, p in pairs(game.connected_players) do
      local ok, err = pcall(helpers.recv_udp, p.index)
      local d = U.pdata(p)
      if ok then d.udp_error = nil elseif d.udp_error == nil then d.udp_error = tostring(err) end
    end
  else
    local ok, err = pcall(helpers.recv_udp)
    local p = game.get_player(1)
    if p then
      local d = U.pdata(p)
      if ok then d.udp_error = nil elseif d.udp_error == nil then d.udp_error = tostring(err) end
    end
  end
end

-- Returns the decoded message table, or nil while a chunked message is still incomplete.
function N.decode(player_index, payload)
  if type(payload) ~= "string" or payload == "" then return nil end
  if payload:sub(1, 2) == "C|" then
    local id, i, n, data = payload:match("^C|(%d+)|(%d+)|(%d+)|(.*)$")
    if not id then return nil end
    i, n = tonumber(i), tonumber(n)
    storage.chunks = storage.chunks or {}
    local key = player_index .. ":" .. id
    local buf = storage.chunks[key]
    if not buf then
      buf = { n = n, got = 0, parts = {}, tick = game.tick }
      storage.chunks[key] = buf
    end
    if not buf.parts[i] then
      buf.parts[i] = data
      buf.got = buf.got + 1
    end
    if buf.got < buf.n then return nil end
    storage.chunks[key] = nil
    payload = table.concat(buf.parts)
  end
  local ok, msg = pcall(helpers.json_to_table, payload)
  if ok and type(msg) == "table" then return msg end
  return nil
end

function N.expire_chunks()
  if not storage.chunks then return end
  for key, buf in pairs(storage.chunks) do
    if game.tick - buf.tick > CHUNK_TTL then storage.chunks[key] = nil end
  end
end

return N
