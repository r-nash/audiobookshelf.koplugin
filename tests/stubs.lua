-- Minimal KOReader stand-ins. LuaSettings is file-backed and behaves like the
-- real one: each open() reads the file, each flush() rewrites the whole file.
local H = { shown = {}, closed = {}, scheduled = {}, requests = {}, online = true, now = 1000, events = {} }
_G.H = H
local function noop() end
local function serialize(v, ind)
  ind = ind or ""
  if type(v) == "table" then
    local keys = {}
    for k in pairs(v) do keys[#keys+1] = k end
    table.sort(keys, function(a,b) return tostring(a) < tostring(b) end)
    local out = {"{\n"}
    for _, k in ipairs(keys) do
      out[#out+1] = ind .. "  [" .. string.format("%q", k) .. "] = " .. serialize(v[k], ind .. "  ") .. ",\n"
    end
    return table.concat(out) .. ind .. "}"
  elseif type(v) == "string" then return string.format("%q", v)
  else return tostring(v) end
end
H.serialize = serialize
local LuaSettings = {}; LuaSettings.__index = LuaSettings
function LuaSettings:open(file)
  local o = setmetatable({ file = file, data = {} }, LuaSettings)
  local f = io.open(file); if f then f:close(); o.data = dofile(file) or {} end
  return o
end
function LuaSettings:readSetting(k, d) local v = self.data[k]; if v == nil then return d end return v end
function LuaSettings:saveSetting(k, v) self.data[k] = v end
function LuaSettings:flush() local f = assert(io.open(self.file, "w")); f:write("return " .. serialize(self.data) .. "\n"); f:close() end
package.preload["luasettings"] = function() return LuaSettings end

local W = {}; W.__index = W
-- extending an auto-table (a stubbed KOReader class) gives a plain class
function W:extend(o) o = o or {}; o.__index = o; return setmetatable(o, rawget(self, "__auto") and W or self) end
function W:new(o) o = o or {}; setmetatable(o, self); if o.init then o:init() end; return o end
function W:onShowKeyboard() end
function W:onClose() end
function W:getInputText() return self.input end
function W:setTitle(t) self.title = t end
local function widget() return W:extend{} end
-- ConfirmBox as KOReader has it: dismissing it (tap outside, Back) calls
-- cancel_callback, the same as the Cancel button; extra buttons also close it.
local ConfirmBox = W:extend{}
function ConfirmBox:onClose() if self.cancel_callback then self.cancel_callback() end end
function ConfirmBox:press(which)
  if which == "ok" then if self.ok_callback then self.ok_callback() end
  elseif which == "cancel" then if self.cancel_callback then self.cancel_callback() end
  else
    for _, row in ipairs(self.other_buttons or {}) do
      for _, b in ipairs(row) do if b.text == which then b.callback() end end
    end
  end
end
package.preload["ui/widget/confirmbox"] = function() return ConfirmBox end
for _, m in ipairs{"ui/widget/infomessage","ui/widget/inputdialog","ui/widget/multiinputdialog",
  "ui/widget/buttondialog","ui/widget/textviewer","ui/widget/spinwidget","ui/widget/container/widgetcontainer"} do
  package.preload[m] = widget
end
-- Menu: just enough of the real Menu's state handling
local Menu = W:extend{}
function Menu:init()
  self.paths = {}; self.page = 1; self.perpage = 10; self.item_table_stack = {}
  self.title_bar = { setTitle = function(_, t) self.shown_title = t end }
  self.page_return_arrow = { enableDisable = function(_, v) self.arrow_enabled = v end }
  self.shown_title = self.title
end
function Menu:updatePageInfo() if #self.item_table > 0 then self.page_return_arrow:enableDisable(#self.paths > 0) end end
function Menu:switchItemTable(title, items, n)
  if title then self.title_bar:setTitle(title) end
  if items then self.item_table = items end
  self.page = n and math.ceil(n / self.perpage) or 1
  self:updatePageInfo()
end
function Menu:setTitleBarLeftIcon(i) self.left_icon = i end
function Menu:onClose() return self:onCloseAllMenus() end
function Menu:onCloseAllMenus() H.menu_closed = true; return true end
package.preload["ui/widget/menu"] = function() return Menu end

package.preload["ui/uimanager"] = function() return {
  show = function(_, w) H.shown[#H.shown+1] = w end,
  close = function(_, w) H.closed[#H.closed+1] = w end,
  scheduleIn = function(_, s, f) H.scheduled[#H.scheduled+1] = { at = H.now + s, f = f } end,
  nextTick = function(_, f) H.scheduled[#H.scheduled+1] = { at = H.now, f = f } end,
  unschedule = function(_, f) for i = #H.scheduled, 1, -1 do if H.scheduled[i].f == f then table.remove(H.scheduled, i) end end end,
  broadcastEvent = function(_, ev) H.events[#H.events+1] = ev end,
} end
function H.advance(sec)
  H.now = H.now + sec
  local due = {}
  for i = #H.scheduled, 1, -1 do if H.scheduled[i].at <= H.now then table.insert(due, 1, table.remove(H.scheduled, i)) end end
  for _, t in ipairs(due) do t.f() end
end
local real_time = os.time
os.time = function(t) if t then return real_time(t) end return H.now end

package.preload["ui/network/manager"] = function() return {
  isOnline = function() return H.online end,
  runWhenOnline = function(_, f) H.ran_when_online = (H.ran_when_online or 0) + 1; f() end,
  -- Wi-Fi connected (what the plugin uses); isOnline also needs internet
  isConnected = function() return H.online end,
  runWhenConnected = function(_, f) H.ran_when_online = (H.ran_when_online or 0) + 1; f() end,
} end
package.preload["dispatcher"] = function() return { registerAction = noop } end
package.preload["gettext"] = function() return function(s) return s end end
package.preload["logger"] = function() return { warn = noop, dbg = noop, info = noop, err = noop } end
package.preload["datastorage"] = function() return { getSettingsDir = function() return H.settings_dir end } end
package.preload["ffi/util"] = function() return {
  template = function(s, ...) local a = {...}; return (s:gsub("%%(%d)", function(i) return tostring(a[tonumber(i)]) end)) end,
  realpath = function(p)
    local h = io.popen("realpath -e '" .. p .. "' 2>/dev/null"); local r = h:read("*l"); h:close(); return r
  end,
} end
package.preload["util"] = function() return {
  urlEncode = function(s) return s end,
  -- like KOReader's: "/" can't be in a filename, and long names are cut
  -- to the limit, keeping the extension
  getSafeFilename = function(name, _, limit)
    name = name:gsub("/", "_")
    limit = limit or 255
    if #name > limit then
      local base, ext = name:match("^(.*)(%.[^.]+)$")
      if base then name = base:sub(1, limit - #ext) .. ext else name = name:sub(1, limit) end
    end
    return name
  end,
  -- like KOReader's partialMD5: samples 1 KiB at offsets 0, 1024, 4096, ...
  -- (bit.lshift(1024, 2i) for i = -1..10; a negative shift gives 0 in LuaJIT)
  partialMD5 = function(file) local f = io.open(file, "rb"); if not f then return nil end
    local parts = {}
    for i = -1, 10 do
      f:seek("set", i == -1 and 0 or 1024 * 4 ^ i)
      local sample = f:read(1024)
      if not sample then break end
      parts[#parts+1] = sample
    end
    f:close(); return "md5:" .. table.concat(parts, "|") end,
} end
package.preload["ui/renderimage"] = function() return {} end
package.preload["ui/event"] = function() return { new = function(_, name, arg) return { name = name, arg = arg } end } end
package.preload["socketutil"] = function() return { set_timeout = function(_, b, t) H.last_timeout = { b, t } end, reset_timeout = noop } end
package.preload["socket"] = function() return { skip = function(n, ...) return select(n + 1, ...) end } end
package.preload["ltn12"] = function() return {
  sink = { table = function(t) return function(chunk) if chunk then t[#t+1] = chunk end return 1 end end, file = function(f) return function(chunk) if chunk then f:write(chunk) else f:close() end return 1 end end },
  source = { string = function(s) return function() local x = s; s = nil; return x end end },
} end
-- tiny JSON: encode flat tables, decode via a server-provided Lua value
package.preload["json"] = function()
  local J = {}
  function J.encode(t)
    local parts = {}
    local keys = {}; for k in pairs(t) do keys[#keys+1] = k end; table.sort(keys)
    for _, k in ipairs(keys) do local v = t[k]
      parts[#parts+1] = string.format("%q:%s", k, type(v) == "string" and string.format("%q", v) or tostring(v)) end
    return "{" .. table.concat(parts, ",") .. "}"
  end
  J.decode = setmetatable({ simple = {} }, { __call = function(_, s) local v = H.decode_map[s]; if v == nil then error("not json") end return v end })
  return J
end
-- fake server: H.routes[method .. " " .. path] = { code, lua_value }
package.preload["socket.http"] = function() return { request = function(req)
  if not H.online then error("network unreachable") end
  -- like the real http.request, a refused connection returns nil, message
  if H.refuse then return nil, "connection refused" end
  local body = req.source and req.source() or nil
  H.requests[#H.requests+1] = { method = req.method, url = req.url, body = body, auth = req.headers.Authorization }
  local path = req.url:gsub("^https?://[^/]+", "")
  local r = H.routes[req.method .. " " .. path:gsub("%?.*$", "")] or { 404, nil, "Not Found" }
  if type(r) == "function" then r = r(body) end
  local text = r[3] or ("json:" .. #H.requests)
  if r[2] ~= nil then H.decode_map[text] = r[2] end
  req.sink(text); req.sink(nil)
  return 1, r[1], {}, "HTTP/1.1 " .. r[1]
end } end
-- KOReader's lfs, on the real filesystem (via the shell; paths are test-made)
package.preload["libs/libkoreader-lfs"] = function() return {
  dir = function(path)
    local h = assert(io.popen("ls -a '" .. path .. "' 2>/dev/null"))
    local names = {}
    for l in h:lines() do names[#names+1] = l end
    h:close()
    local i = 0
    return function() i = i + 1; return names[i] end
  end,
  attributes = function(path, key)
    local r = os.execute("test -d '" .. path .. "'")
    local is_dir = r == 0 or r == true
    local mode, size
    if is_dir then mode = "directory"
    else
      local f = io.open(path, "rb")
      if not f then return nil end
      size = f:seek("end"); f:close(); mode = "file"
    end
    local attrs = { mode = mode, size = size }
    if key then return attrs[key] end
    return attrs
  end,
} end
-- KOReader's sidecar settings: H.doc_props[path] = { title, authors }
H.doc_props = {}
-- Custom metadata and covers live in "<book without extension>.sdr/", as with
-- KOReader's default "next to the book" setting.
local function sdr(path) return (path:gsub("%.[^./]+$", "")) .. ".sdr" end
local function exists(path) local f = io.open(path, "rb"); if f then f:close() return true end return false end
local SettingsFile = {}; SettingsFile.__index = SettingsFile
function SettingsFile:readSetting(k) return self.data[k] end
function SettingsFile:saveSetting(k, v) self.data[k] = v end
function SettingsFile:flushCustomMetadata(doc_path)
  os.execute("mkdir -p '" .. sdr(doc_path) .. "'")
  local f = io.open(sdr(doc_path) .. "/custom_metadata.lua", "w")
  if not f then return nil end
  f:write("return " .. serialize(self.data) .. "\n"); f:close(); return true
end
package.preload["docsettings"] = function() return {
  hasSidecarFile = function(_, path) return H.doc_props[path] ~= nil end,
  open = function(_, path) return { readSetting = function(_, k) if k == "doc_props" then return H.doc_props[path] end end } end,
  findCustomMetadataFile = function(_, path) local f = sdr(path) .. "/custom_metadata.lua"; if exists(f) then return f end end,
  openSettingsFile = function(file)
    local data = {}
    if file and exists(file) then data = dofile(file) or {} end
    return setmetatable({ data = data, sidecar_file = file }, SettingsFile)
  end,
  findCustomCoverFile = function(_, path)
    for _, ext in ipairs{ "jpg", "png" } do local f = sdr(path) .. "/cover." .. ext; if exists(f) then return f end end
  end,
  flushCustomCover = function(_, doc_path, image)
    os.execute("mkdir -p '" .. sdr(doc_path) .. "'")
    local src = io.open(image, "rb"); if not src then return nil end
    local data = src:read("*a"); src:close()
    local ext = image:match("%.([^.]+)$"):lower()
    local f = io.open(sdr(doc_path) .. "/cover." .. ext, "wb"); f:write(data); f:close(); return true
  end,
  removeSidecarDir = function(dir) os.execute("rmdir '" .. dir .. "' 2>/dev/null") end,
} end
H.sdr = sdr
-- the book's own metadata, as KOReader reads it from the file: H.file_props[path]
H.file_props = {}; H.opened_docs = {}
package.preload["apps/filemanager/filemanagerbookinfo"] = function() return {
  getDocProps = function(_, path, _, no_open)
    if not no_open then H.opened_docs[path] = true end
    -- a book KOReader never opened: nothing known without opening it
    if no_open and H.unopened and H.unopened[path] then return {} end
    local p = H.file_props[path] or {}
    local copy = {}; for k, v in pairs(p) do copy[k] = v end
    return copy
  end,
} end
H.decode_map = {}
-- folder chooser: records the call; tests pick a folder with H.choose_dir(path)
package.preload["ui/downloadmgr"] = function() return {
  new = function(_, o) o.chooseDir = function(self, dir) H.chooser = self; H.chooser_start = dir end; return o end,
} end
function H.choose_dir(path) H.chooser.onConfirm(path) end
H.routes = {}
-- A progress record that behaves like Audiobookshelf's: a PATCH stores the
-- fields and gives the record a new lastUpdate; GET returns it (404 before
-- the first write). Other devices are simulated with srv:other_device{...}.
local last_update_counter = 0
local function bump() last_update_counter = last_update_counter + 1; return H.now * 1000 + last_update_counter end
function H.progress_server(id)
  local srv = { record = nil }
  function srv:other_device(fields)
    self.record = self.record or {}
    for k, v in pairs(fields) do self.record[k] = v end
    self.record.lastUpdate = bump()
  end
  H.routes["GET /api/me/progress/" .. id] = function()
    if srv.get_fail then return { 500, nil, "err" } end
    if not srv.record then return { 404, nil, "Not Found" } end
    local copy = {}; for k, v in pairs(srv.record) do copy[k] = v end
    return { 200, copy }
  end
  H.routes["PATCH /api/me/progress/" .. id] = function(body)
    if srv.patch_fail then return { 502, nil, "Bad Gateway" } end
    srv.record = srv.record or {}
    for k, v in (body or ""):gmatch('"(%w+)":([^,}]+)') do
      if v == "true" then srv.record[k] = true elseif v == "false" then srv.record[k] = false else srv.record[k] = tonumber(v) end
    end
    srv.record.lastUpdate = bump()
    if srv.after_patch then srv.after_patch() end
    return { 200, nil, "OK" }
  end
  return srv
end
-- Any other KOReader UI module (only needed by the book page widgets): a generic widget class.
table.insert(package.loaders, function(name)
  if name:match("^ui/") or name:match("^ffi/") or name:match("^apps/") or name:match("^document/")
     or name:match("^libs/") or name == "device" then
    -- deep auto-table: any field is another auto-table, so module-level
    -- lookups like Size.padding.fullscreen work
    local function auto()
      -- callable too, so layout code like Screen:getSize() or
      -- Font:getFace() runs and gets another auto-table back
      return setmetatable(W:extend{ __auto = true }, { __index = function(t, k)
        if W[k] then return W[k] end
        local v = auto(); rawset(t, k, v); return v end,
        __call = function() return auto() end })
    end
    return function() return auto() end
  end
end)
return H
