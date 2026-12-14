-- Minimal stand-in for Factorio's GUI API, strict enough to catch mistakes:
-- unknown element types, unknown style names, unknown style properties,
-- unknown sprites, and duplicate sibling names all raise errors.

local STUB = {}
STUB.known_styles = {}   -- filled by the harness
STUB.known_sprites = {}  -- filled by the harness

local TYPES = {
  ["button"]=1, ["sprite-button"]=1, ["checkbox"]=1, ["flow"]=1, ["frame"]=1, ["label"]=1, ["line"]=1,
  ["progressbar"]=1, ["table"]=1, ["textfield"]=1, ["radiobutton"]=1, ["sprite"]=1, ["scroll-pane"]=1,
  ["drop-down"]=1, ["list-box"]=1, ["text-box"]=1, ["empty-widget"]=1, ["tabbed-pane"]=1, ["tab"]=1, ["switch"]=1,
}

local STYLE_PROPS = {
  width=1, height=1, minimal_width=1, maximal_width=1, minimal_height=1, maximal_height=1,
  horizontally_stretchable=1, vertically_stretchable=1, horizontally_squashable=1, vertically_squashable=1,
  padding=1, top_padding=1, bottom_padding=1, left_padding=1, right_padding=1,
  margin=1, top_margin=1, bottom_margin=1, left_margin=1, right_margin=1,
  font=1, font_color=1, single_line=1, vertical_align=1, horizontal_align=1,
  horizontal_spacing=1, vertical_spacing=1, size=1, color=1,
}

local ELEM_PROPS = {
  caption=1, text=1, state=1, visible=1, enabled=1, number=1, sprite=1, tooltip=1, location=1,
  selected_index=1, selected_tab_index=1, items=1, drag_target=1, word_wrap=1, value=1, tags=1,
  toggled=1, ignored_by_interaction=1, resize_to_sprite=1, style=1, numeric=1, allow_decimal=1, allow_negative=1,
}

local ADD_KEYS = {
  type=1, name=1, caption=1, tooltip=1, style=1, tags=1, direction=1, sprite=1, number=1, text=1, state=1,
  items=1, selected_index=1, value=1, column_count=1, vertical_scroll_policy=1, horizontal_scroll_policy=1,
  ignored_by_interaction=1, resize_to_sprite=1, numeric=1, allow_decimal=1, allow_negative=1, enabled=1, visible=1,
}

local FONTS = { ["default"]=1, ["default-small"]=1, ["default-bold"]=1, ["default-semibold"]=1, ["default-small-bold"]=1,
  ["default-small-semibold"]=1, ["default-large"]=1, ["default-large-semibold"]=1, ["default-large-bold"]=1 }

local function check_sprite(path)
  if path == nil or path == "" then return end
  if not STUB.known_sprites[path] then error("unknown sprite '" .. tostring(path) .. "'", 3) end
end

local function new_style(el)
  local data = {}
  return setmetatable({}, {
    __index = function(_, k) return data[k] end,
    __newindex = function(_, k, v)
      if not STYLE_PROPS[k] then error("unknown style property '" .. tostring(k) .. "' on " .. el.type, 2) end
      if k == "font" and not FONTS[v] then error("unknown font '" .. tostring(v) .. "'", 2) end
      if k == "single_line" and not (el.type == "label") then error("single_line set on " .. el.type, 2) end
      -- Factorio: "Expected Table or Flow or VerticalFlow or TabbedPane style type"
      if (k == "horizontal_spacing" or k == "vertical_spacing") and not (el.type == "flow" or el.type == "table" or el.type == "tabbed-pane") then
        error(k .. " set on " .. el.type .. " (only flow/table/tabbed-pane)", 2)
      end
      if (k == "vertical_align" or k == "horizontal_align") and not (el.type == "flow" or el.type == "table") then
        error(k .. " set on " .. el.type .. " (only flow/table)", 2)
      end
      data[k] = v
    end,
  })
end

local Element = {}

local function make(spec, parent, player)
  if not TYPES[spec.type] then error("unknown GUI element type '" .. tostring(spec.type) .. "'", 3) end
  for k in pairs(spec) do
    if not ADD_KEYS[k] then error("unknown add{} key '" .. tostring(k) .. "' for " .. spec.type, 3) end
  end
  if spec.style and not STUB.known_styles[spec.style] then error("unknown style '" .. tostring(spec.style) .. "'", 3) end
  if spec.sprite then check_sprite(spec.sprite) end
  local raw = {
    type = spec.type, name = spec.name or "", children_list = {}, parent_el = parent, player = player,
    props = {}, valid = true,
  }
  local el = setmetatable(raw, Element)
  rawset(raw, "style_obj", new_style(raw))
  for k, v in pairs(spec) do
    if k ~= "type" and k ~= "name" and k ~= "style" and k ~= "direction" and k ~= "column_count"
      and k ~= "vertical_scroll_policy" and k ~= "horizontal_scroll_policy" then
      raw.props[k] = v
    end
  end
  raw.props.tags = spec.tags or {}
  raw.props.style_name = spec.style
  if spec.type == "checkbox" or spec.type == "radiobutton" then
    if spec.state == nil then error(spec.type .. " needs state", 3) end
  end
  if spec.type == "textfield" or spec.type == "text-box" then raw.props.text = spec.text or "" end
  return el
end

Element.__index = function(self, k)
  local raw = rawget(self, "props")
  if k == "valid" then return rawget(self, "valid") end
  if k == "type" then return rawget(self, "type") end
  if k == "name" then return rawget(self, "name") end
  if k == "style" then return rawget(self, "style_obj") end
  if k == "parent" then return rawget(self, "parent_el") end
  if k == "children" then
    local out = {}
    for i, c in ipairs(rawget(self, "children_list")) do out[i] = c end
    return out
  end
  if k == "tags" then return raw.tags end
  if Element.methods[k] then return Element.methods[k](self) end
  if not rawget(self, "valid") then error("element is not valid (reading " .. tostring(k) .. ")", 2) end
  for _, c in ipairs(rawget(self, "children_list")) do
    if c.name == k and k ~= "" then return c end
  end
  if raw[k] ~= nil then return raw[k] end
  if ELEM_PROPS[k] then return nil end
  return nil
end

Element.__newindex = function(self, k, v)
  if not rawget(self, "valid") then error("element is not valid (writing " .. tostring(k) .. ")", 2) end
  if not ELEM_PROPS[k] then error("unknown element property '" .. tostring(k) .. "'", 2) end
  if k == "sprite" then check_sprite(v) end
  if k == "location" then
    if type(v) ~= "table" then error("bad location", 2) end
    v = { x = v.x or v[1], y = v.y or v[2] }
  end
  rawget(self, "props")[k] = v
end

Element.__eq = function(a, b) return rawequal(a, b) end

Element.methods = {}
function Element.methods.add(self)
  return function(spec)
    if spec.name then
      for _, c in ipairs(rawget(self, "children_list")) do
        if c.name == spec.name then error("duplicate child name '" .. spec.name .. "'", 2) end
      end
    end
    local c = make(spec, self, rawget(self, "player"))
    table.insert(rawget(self, "children_list"), c)
    return c
  end
end
function Element.methods.destroy(self)
  return function()
    local p = rawget(self, "parent_el")
    if p then
      local list = rawget(p, "children_list")
      for i, c in ipairs(list) do if rawequal(c, self) then table.remove(list, i) break end end
    end
    local function kill(e)
      rawset(e, "valid", false)
      for _, c in ipairs(rawget(e, "children_list")) do kill(c) end
    end
    kill(self)
  end
end
function Element.methods.clear(self)
  return function()
    for _, c in ipairs(self.children) do c.destroy() end
  end
end
function Element.methods.force_auto_center(self) return function() rawget(self, "props").location = { x = 500, y = 200 } end end
function Element.methods.scroll_to_bottom(self)
  return function()
    local g = _G or {}
    g.__scroll_calls = (g.__scroll_calls or 0) + 1
  end
end
function Element.methods.add_tab(self)
  return function(tab, content)
    if tab.type ~= "tab" then error("add_tab needs a tab", 2) end
    rawget(self, "props").tabs = rawget(self, "props").tabs or {}
    table.insert(rawget(self, "props").tabs, { tab = tab, content = content })
  end
end

function STUB.root(player, name)
  local r = make({ type = "flow", name = name }, nil, player)
  return r
end

function STUB.walk(el, fn)
  fn(el)
  for _, c in ipairs(rawget(el, "children_list")) do STUB.walk(c, fn) end
end

function STUB.find(el, pred)
  local found
  STUB.walk(el, function(e) if not found and pred(e) then found = e end end)
  return found
end

function STUB.find_all(el, pred)
  local out = {}
  STUB.walk(el, function(e) if pred(e) then out[#out + 1] = e end end)
  return out
end

-- Text dump of a GUI tree, for eyeballing.
function STUB.dump(el, depth)
  depth = depth or 0
  local p = rawget(el, "props")
  local parts = { string.rep("  ", depth) .. el.type }
  if el.name ~= "" then parts[#parts + 1] = "#" .. el.name end
  if p.style_name then parts[#parts + 1] = "<" .. p.style_name .. ">" end
  if p.caption then parts[#parts + 1] = string.format("%q", tostring(p.caption)) end
  if p.text and p.text ~= "" then parts[#parts + 1] = "text=" .. string.format("%q", p.text) end
  if p.tags and p.tags.oc then parts[#parts + 1] = "[oc=" .. p.tags.oc .. "]" end
  if p.visible == false then parts[#parts + 1] = "(hidden)" end
  local lines = { table.concat(parts, " ") }
  for _, c in ipairs(rawget(el, "children_list")) do lines[#lines + 1] = STUB.dump(c, depth + 1) end
  return table.concat(lines, "\n")
end

return STUB
