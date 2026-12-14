local plugin, settings_dir = arg[1], arg[2]
package.path = plugin .. "/?.lua;" .. package.path
local H = dofile(arg[0]:gsub("tests%.lua$", "stubs.lua"))
H.settings_dir = settings_dir
local pass = 0
local function check(cond, msg) if not cond then error("FAIL: " .. msg, 2) end pass = pass + 1 end
local function last_shown() return H.shown[#H.shown] end
local cfg = plugin .. "/audiobookshelf_config.lua"
check(io.open(cfg) == nil, "test starts with no config file")

-- 1. Everything loads with the config file missing ---------------------------
-- the book page: its real init runs (fetching the details), and only the
-- layout it builds from them is stood in for
package.preload["audiobookshelf/bookdetailswidget"] = function()
  local BDW = assert(loadfile(plugin .. "/audiobookshelf/bookdetailswidget.lua"))()
  BDW.getDetailsContent = function() return {} end
  return BDW
end
local Main = require("main")
for _, m in ipairs{"audiobookshelf/audiobookshelfapi","audiobookshelf/audiobookshelfbrowser",
  "audiobookshelf/progresssync","audiobookshelf/bookmapping","audiobookshelf/settings",
  "audiobookshelf/batchdownload","audiobookshelf/autolink","audiobookshelf/autolinkui",
  "audiobookshelf/metadatasync","audiobookshelf/metadatasyncui","audiobookshelf/audiobookposition"} do
  check(pcall(require, m), "module loads without config: " .. m)
end
local menu_items = {}
local fm = Main:new{ ui = { menu = { registerToMainMenu = function(_, p) p:addToMainMenu(menu_items) end } } }
check(menu_items.audiobookshelf ~= nil, "Audiobookshelf menu entry registered without config")
local link_item = menu_items.audiobookshelf.sub_item_table[7]
check(menu_items.audiobookshelf.sub_item_table[6].text == "Jump to audiobook position", "audiobook jump in the menu")
check(menu_items.audiobookshelf.sub_item_table[3].text == "Update book metadata…", "metadata update in the menu")
check(menu_items.audiobookshelf.sub_item_table[2].text == "Link books in a folder…", "folder linking in the menu")
check(link_item.text_func() == "Open a book to link or sync progress", "file browser explains why sync items are unavailable")
check(dofile(plugin .. "/_meta.lua").name == nil, "_meta.lua has no deprecated name field")
local Api = require("audiobookshelf/audiobookshelfapi")
check(Api:getLibraries() == nil and #H.requests == 0, "unconfigured API fails quietly without a request")

local Browser = require("audiobookshelf/audiobookshelfbrowser")
local b = Browser:new{}
check(#b.item_table == 0, "empty library list when unconfigured")
H.advance(0)
check(b.settings_dialog ~= nil, "settings dialog opens automatically when unconfigured")

-- 2. Saving settings works and reloads libraries -----------------------------
H.routes["GET /api/libraries"] = { 200, { libraries = { { name = "Books", id = "L1" } } } }
b.settings_dialog.getFields = function() return { "https://abs.example/ ", "tok123" } end
b.settings_dialog.onClose = function() end
b.settings_dialog.buttons[1][2].callback()
check(#b.item_table == 1 and b.item_table[1].text == "Books", "libraries load right after saving settings")
check(H.requests[#H.requests].url == "https://abs.example/api/libraries", "trailing slash and spaces trimmed from server URL")
check(H.requests[#H.requests].auth == "Bearer tok123", "token sent")

-- 3. One shared settings store -------------------------------------------------
fm:saveSyncSetting("page_threshold", 7)
local saved = dofile(cfg)
check(saved.server == "https://abs.example/ " and saved.token == "tok123" and saved.sync.page_threshold == 7,
  "server, token and sync settings all survive together in the config file")
check(fm:getSyncSettings().auto_pull_on_open == true, "unsaved sync options fall back to defaults")

-- 4. Navigation with series ---------------------------------------------------
local function item(id, title, author, series) return { id = id, media = { metadata = { title = title, authorName = author, seriesName = series } } } end
H.routes["GET /api/libraries/L1/items"] = { 200, { results = {
  item("a", "Anathem", "Neal Stephenson", ""),
  item("d2", "Carl's Doomsday Scenario", "Matt Dinniman", "Dungeon Crawler Carl #2"),
  item("d1", "Dungeon Crawler Carl", "Matt Dinniman", "Dungeon Crawler Carl #1"),
  item("h10", "He Who Fights with Monsters 10", "Shirtaloon", "He Who Fights with Monsters #10"),
  item("h2", "He Who Fights with Monsters 2", "Shirtaloon", "He Who Fights with Monsters #2"),
  item("x", "Crossover", "Someone", "Zeta Saga #1, Alpha Saga #3"),
  item("n", "No Author", nil, nil),
} } }
b:onMenuSelect(b.item_table[1])
check(b.level == "library" and #b.paths == 1 and b.shown_title == "Books", "opened library")
check(b.arrow_enabled == true and b.left_icon == "appbar.search", "back arrow and search icon in library")
local texts = {} for i, e in ipairs(b.item_table) do texts[i] = e.text end
check(texts[1] == "Dungeon Crawler Carl" and texts[2] == "He Who Fights with Monsters" and texts[3] == "Zeta Saga",
  "series first, alphabetical, multi-series book under its first series: " .. table.concat(texts, " | "))
check(b.item_table[1].mandatory == "2 books", "series shows book count")
check(texts[4] == "Anathem by Neal Stephenson" and texts[5] == "No Author", "loose books as 'title by author', missing author OK")
local library_table = b.item_table
b.page = 2
b:onMenuSelect(b.item_table[2])
check(b.level == "series" and #b.paths == 2 and b.shown_title == "He Who Fights with Monsters", "opened series")
check(b.item_table[1].text == "2. He Who Fights with Monsters 2 by Shirtaloon" and b.item_table[2].text:sub(1,3) == "10.",
  "series books in numeric reading order (2 before 10)")
local function shown_book_pages() local n = 0 for _, w in ipairs(H.shown) do if w.book_id then n = n + 1 end end return n end
local pages_before = shown_book_pages()
b:onMenuSelect(b.item_table[1])
check(shown_book_pages() == pages_before and last_shown().text:find("Could not load book details", 1, true),
  "book page not shown when its details fail to load; the reason is: " .. tostring(last_shown().text) .. " pages " .. shown_book_pages() .. "/" .. pages_before)
H.routes["GET /api/items/h2"] = { 200, { id = "h2" } }
b:onMenuSelect(b.item_table[1])
check(last_shown().book_id == "h2" and not H.menu_closed, "book page opens over the list")
H.routes["GET /api/items/h2"] = { 200, nil, "<html>proxy error</html>" }
pages_before = shown_book_pages()
b:onMenuSelect(b.item_table[1])
check(shown_book_pages() == pages_before, "a non-JSON 200 response counts as a failure")
local with_ebook = item("d1", "Dungeon Crawler Carl", "Matt Dinniman", ""); with_ebook.media.ebookFile = { ino = "1" }
H.routes["GET /api/libraries/L1/search"] = { 200, { book = { { libraryItem = with_ebook },
  { libraryItem = item("au", "Audio Only", "Someone", "") } } } }
b:onLeftButtonTap(); check(b.search_dialog ~= nil, "search available inside a series")
b:loadLibrarySearch("carl"); b:loadLibrarySearch("carl again")
check(b.level == "search" and #b.paths == 3, "repeat search replaces results instead of stacking")
check(#b.item_table == 1 and b.item_table[1].id == "d1", "search lists only items with an ebook")
check(H.requests[#H.requests - 1].url:find("limit=500", 1, true) or H.requests[#H.requests].url:find("limit=500", 1, true),
  "search asks for more than the server's default 12 results")
local search_route = H.routes["GET /api/libraries/L1/search"]
H.routes["GET /api/libraries/L1/search"] = { 200, { book = { { libraryItem = item("au", "Audio Only", "Someone", "") } } } }
local paths_before = #b.paths
b:loadLibrarySearch("audio")
check(#b.paths == paths_before and last_shown().text == 'No ebooks found for "audio".', "nothing with an ebook: says so, list unchanged")
H.routes["GET /api/libraries/L1/search"] = search_route
check(b:onClose() and b.level == "series" and b.shown_title == "He Who Fights with Monsters", "X from search returns to the series")
check(b:onReturn() and b.level == "library" and b.item_table == library_table and b.page == 2, "back from series returns to the library, same page")
check(b:onClose() and b.level == "abs" and b.left_icon == "appbar.settings" and b.library_id == nil, "back to library list")
check(not H.menu_closed, "plugin still open after stepping back")
b:onClose(); check(H.menu_closed, "X at the top level closes the plugin")
H.menu_closed = nil
H.routes["GET /api/libraries/L1/items"] = { 500, nil, "err" }
local b2 = Browser:new{}; b2:onMenuSelect(b2.item_table[1])
check(b2.level == "abs" and #b2.paths == 0, "failed library load leaves navigation intact")

-- 5. Progress sync -------------------------------------------------------------
local BookMapping = require("audiobookshelf/bookmapping")
local PS = require("audiobookshelf/progresssync")
local page, total = 50, 100
local reader_events = {}
local ui = { menu = { registerToMainMenu = function() end },
  document = { file = "/mnt/us/books/hwfwm5.epub", info = { has_pages = false },
    getPageCount = function() return total end, getProps = function() return {} end },
  rolling = { getLastPercent = function() return page / total end },
  getCurrentPage = function() return page end,
  handleEvent = function(_, ev) reader_events[#reader_events+1] = ev end }
BookMapping:setMapping(ui.document.file, "h5", 77, "HWFWM 5")
check(io.open(settings_dir .. "/audiobookshelf_mappings.lua") ~= nil, "links stored in KOReader's settings folder")
local reader = Main:new{ ui = ui }
local function progress_requests(method)
  local n, last = 0, nil
  for _, r in ipairs(H.requests) do if r.url:find("/api/me/progress/h5", 1, true) and r.method == method then n = n + 1; last = r end end
  return n, last
end
local srv = H.progress_server("h5")
H.routes["GET /api/items/h5"] = { 200, { id = "h5" } }
local function seen() return BookMapping:getMapping(ui.document.file).server_percent end
local shown_before = #H.shown
reader:onReaderReady(); H.advance(1)
check(progress_requests("GET") == 1 and #H.shown == shown_before, "no server progress yet: checked quietly, no popup")
check(progress_requests("PATCH") == 1 and select(2, progress_requests("PATCH")).body == '{"ebookProgress":0.5}',
  "and this device's position is sent")

H.advance(30)
for i = 1, 6 do page = page + 1; reader:onPageUpdate(page) end
check(progress_requests("PATCH") == 1, "no request while turning pages")
H.advance(5); page = page + 1; reader:onPageUpdate(page)
H.advance(9); check(progress_requests("PATCH") == 1, "push keeps waiting while pages keep turning")
H.advance(2)
local n, last = progress_requests("PATCH")
check(n == 2 and last.body == '{"ebookProgress":0.57}', "one push after the pause, no isFinished: " .. tostring(last and last.body))
check(H.last_timeout[1] == 3 and H.last_timeout[2] == 6, "short timeouts on sync requests")
check(seen() == 0.57 and BookMapping:getMapping(ui.document.file).synced_percent == 0.57,
  "after a push, the pushed position is remembered as the server's")
check(progress_requests("GET") == 2, "an automatic push reads the server first, and nothing after")

page = 100; H.advance(30); reader:onSuspend()
n, last = progress_requests("PATCH")
check(n == 3 and last.body == '{"ebookProgress":1,"isFinished":true}', "suspend pushes; end of book marks it finished: " .. tostring(last and last.body))

H.online = false; H.advance(60)
for i = 1, 6 do reader:onPageUpdate(i) end; H.advance(20); reader:onSuspend()
check(progress_requests("PATCH") == 3, "offline: no sync attempts")
H.online = true

srv.patch_fail = true
H.advance(60); page = 40; reader:onSuspend()
check(progress_requests("PATCH") == 4, "attempted once while server is down")
H.advance(60); for i = 1, 6 do reader:onPageUpdate(10 + i) end; H.advance(20); reader:onSuspend()
check(progress_requests("PATCH") == 4, "backs off after a failure instead of retrying every few pages")
srv.patch_fail = nil
H.advance(700); reader:onSuspend()
check(progress_requests("PATCH") == 5, "resumes after the back-off period")

srv:other_device{ ebookProgress = 0.8 }
page = 40; reader:onReaderReady(); H.advance(1)
local box = last_shown()
check(box.ok_text == "Use server" and box.text:find("Server is ahead"), "asks before jumping to the server position")
check(box.text:find("(40%)", 1, true) and not box.text:find("%%", 1, true), "percentages shown with a single %: " .. box.text)
box:press("ok")
check(reader_events[#reader_events].name == "GotoPercent" and reader_events[#reader_events].arg == 80, "jumps to the server percentage")

local before = H.ran_when_online or 0
H.advance(30); reader:onABSPushProgress()
check((H.ran_when_online or 0) == before + 1 and progress_requests("PATCH") == 6, "manual push turns Wi-Fi on first and pushes")

-- (pages before sync was set to 7 in section 3)
H.advance(60)
for i = 1, 7 do page = page + 1; reader:onPageUpdate(page) end
check(PS.push_task ~= nil, "push scheduled after 7 page turns")
local pending = #H.scheduled
reader:onCloseDocument()
check(#H.scheduled < pending, "closing the book cancels the pending push")
check(progress_requests("PATCH") == 7, "closing the book pushes once")
check(PS.current_mapping == nil, "sync state cleared after close")
H.advance(60); check(progress_requests("PATCH") == 7, "no stray push after the book is closed")

local EB = io.open(plugin .. "/audiobookshelf/ebookfilewidget.lua"):read("*a")
check(EB:find("BookMapping:linkDownload(full_path, self.is_primary,", 1, true), "download links through linkDownload")
-- 7. 0.2.1: read status, podcast libraries --------------------------------------
H.routes["GET /api/libraries"] = { 200, { libraries = {
  { name = "Books", id = "L1", mediaType = "book" }, { name = "Podcasts", id = "P1", mediaType = "podcast" } } } }
H.routes["GET /api/libraries/L1/items"] = { 200, { results = {
  item("a", "Anathem", "Neal Stephenson", ""),
  item("b", "Blindsight", "Peter Watts", ""),
  item("c", "Children of Time", "Adrian Tchaikovsky", ""),
  item("h1", "HWFWM 1", "Shirtaloon", "He Who Fights with Monsters #1"),
  item("h2", "HWFWM 2", "Shirtaloon", "He Who Fights with Monsters #2"),
  item("h3", "HWFWM 3", "Shirtaloon", "He Who Fights with Monsters #3"),
  item("d1", "Dungeon Crawler Carl", "Matt Dinniman", "Dungeon Crawler Carl #1"),
} } }
H.routes["GET /api/me"] = { 200, { mediaProgress = {
  { libraryItemId = "a", isFinished = true },
  { libraryItemId = "b", ebookProgress = 0.3, progress = 0 },
  { libraryItemId = "h1", isFinished = true }, { libraryItemId = "h2", isFinished = true },
  { libraryItemId = "h3", ebookProgress = 0, progress = 0.4, currentTime = 1200 },
  { libraryItemId = "c", episodeId = "ep1", isFinished = true },
} } }
local b3 = Browser:new{}
check(#b3.item_table == 1 and b3.item_table[1].text == "Books", "podcast libraries hidden")
b3:onMenuSelect(b3.item_table[1])
local t = {} for i, e in ipairs(b3.item_table) do t[i] = e.text end
check(t[1] == "○ Dungeon Crawler Carl" and b3.item_table[1].mandatory == "0/1 read", "unstarted series: " .. t[1])
check(t[2] == "◐ He Who Fights with Monsters" and b3.item_table[2].mandatory == "2/3 read", "series in progress with count: " .. t[2])
check(t[3] == "● Anathem by Neal Stephenson", "finished book marked")
check(t[4] == "◐ Blindsight by Peter Watts", "ebook in progress marked")
check(t[5] == "○ Children of Time by Adrian Tchaikovsky", "podcast-episode progress ignored, book unstarted")
b3:onMenuSelect(b3.item_table[2])
check(b3.item_table[1].text == "● 1. HWFWM 1 by Shirtaloon" and b3.item_table[3].text == "◐ 3. HWFWM 3 by Shirtaloon",
  "marks before the series number; audiobook listening counts as started: " .. b3.item_table[3].text)
H.routes["GET /api/me"] = { 500, nil, "err" }
b3:onClose(); b3:onClose(); check(b3.level == "abs", "two Backs from a series reach the library list"); b3:onMenuSelect(b3.item_table[1])
check(b3.item_table[3].text == "Anathem by Neal Stephenson" and b3.item_table[2].mandatory == "3 books",
  "if progress can't be fetched, the list still shows, without marks")

-- 8. No loop variable named _ hides gettext ------------------------------------
for _, f in ipairs{"main.lua","audiobookshelf/audiobookshelfbrowser.lua","audiobookshelf/progresssync.lua",
  "audiobookshelf/audiobookshelfapi.lua","audiobookshelf/bookdetailswidget.lua","audiobookshelf/ebookfilewidget.lua",
  "audiobookshelf/batchdownload.lua","audiobookshelf/autolink.lua","audiobookshelf/autolinkui.lua",
  "audiobookshelf/metadatasync.lua","audiobookshelf/metadatasyncui.lua","audiobookshelf/audiobookposition.lua"} do
  local depth
  local n = 0
  for line in io.lines(plugin .. "/" .. f) do
    n = n + 1
    if line:match("local%s+_%s*[,=]") and not line:find('require("gettext")', 1, true) then
      -- a local named _ hides gettext for the rest of its scope
      local rest_uses = false
      local m = 0
      for later in io.lines(plugin .. "/" .. f) do
        m = m + 1
        if m > n and m <= n + 40 and later:find("%f[%w_]_%(") then rest_uses = true break end
        if m > n and later:match("^%s*end%f[%W]") and #later:match("^(%s*)") < #line:match("^(%s*)") then break end
      end
      check(not rest_uses, f .. ":" .. n .. " 'local _' hides gettext for a later _() call")
    end
    local ind = line:match("^(%s*)for _,")
    if ind then depth = #ind
    elseif depth then
      if line:match("^" .. string.rep(" ", depth) .. "end%f[%W]") then depth = nil
      else check(not line:find("%f[%w_]_%("), f .. ":" .. n .. " calls _() inside a 'for _,' loop") end
    end
  end
end
-- 9. Downloads never destroy an existing file ----------------------------------
local Api = require("audiobookshelf/audiobookshelfapi")
local function slurp(f) local h = io.open(f, "rb"); if not h then return nil end local d = h:read("*a"); h:close(); return d end
local book = settings_dir .. "/book.epub"
local h = io.open(book, "wb"); h:write("original"); h:close()
H.routes["GET /api/items/b1/file/7/download"] = { 500, nil, "<html>error</html>" }
check(Api:downloadFile("b1", "7", "book.epub", settings_dir) == 500, "failed download reports its code")
check(slurp(book) == "original", "failed download leaves the existing file untouched")
check(slurp(book .. ".part") == nil, "failed download leaves no partial file")
H.routes["GET /api/items/b1/file/7/download"] = { 200, nil, "new book" }
check(Api:downloadFile("b1", "7", "book.epub", settings_dir) == 200, "download succeeds")
check(slurp(book) == "new book" and slurp(book .. ".part") == nil, "successful download replaces the file")

-- 10. Sync uses only the ebook position, and never overwrites another device's -----
H.advance(700)
PS.backoff_until = 0
srv.record = nil
BookMapping:setServerState(ui.document.file, nil, nil)   -- a fresh start on both sides
-- listening only: the server's record has ebookProgress 0
srv:other_device{ ebookProgress = 0, progress = 0.6, currentTime = 3000 }
page = 40
reader:onReaderReady(); H.advance(1)   -- reopen the book closed in section 5
check(PS.current_mapping ~= nil, "book linked again on reopen")
local patches = progress_requests("PATCH")
local function prompt_count() local c = 0 for _, w in ipairs(H.shown) do if w.ok_text == "Use server" then c = c + 1 end end return c end
local function reopen(p) H.advance(60); page = p; reader:onCloseDocument(); reader:onReaderReady(); H.advance(1) end

check(srv.record.ebookProgress == 0.4 and srv.record.progress == 0.6,
  "no ebook position on the server: this device's sent on open, the listening position left alone")
reader:onABSPullProgress()
check(last_shown().text == "Progress is already in sync.", "audiobook position is not offered as the ebook position: " .. tostring(last_shown().text))
check(not reader_events[#reader_events] or reader_events[#reader_events].arg ~= 60, "no jump to the listening position")
srv:other_device{ progress = 0.7 }   -- another listening session
local prompts = prompt_count()
reopen(41)
check(prompt_count() == prompts, "listening elsewhere (ebookProgress 0) brings no prompt on open")
patches = progress_requests("PATCH")
H.advance(30); page = 42; reader:onSuspend()
local np, lastp = progress_requests("PATCH")
check(np == patches + 1 and lastp.body == '{"ebookProgress":0.42}', "and doesn't block automatic pushes")

-- listening after reading: the record (and its lastUpdate) changes, the ebook position doesn't
srv:other_device{ progress = 0.75, currentTime = 3600 }
prompts = prompt_count()
H.advance(60); page = 48
for i = 1, 7 do reader:onPageUpdate(page) end
H.advance(12)
np, lastp = progress_requests("PATCH")
check(prompt_count() == prompts and np == patches + 2 and lastp.body == '{"ebookProgress":0.48}',
  "listening elsewhere after reading: no prompt, page-turn push goes ahead")

-- offline reading: server unchanged since this device's push, this device ahead
reopen(60)
np, lastp = progress_requests("PATCH")
check(prompt_count() == prompts and np == patches + 3 and lastp.body == '{"ebookProgress":0.6}',
  "on open, server behind but unchanged: local position pushed without asking")
local function patches_now() return (progress_requests("PATCH")) end

-- the book restarted on another device: server behind and changed
srv:other_device{ ebookProgress = 0.05 }
local base = patches_now()
reopen(60)
check(patches_now() == base, "server changed elsewhere: not overwritten on open")
local box2 = last_shown()
check(box2.text and box2.text:find("changed elsewhere", 1, true) and box2.text:find("Server is behind", 1, true),
  "server changed elsewhere: asks instead")
check(box2.cancel_text == "Later" and box2.flush_events_on_show, "dismissing means later; a tap in flight can't hit it")

-- dismissing the prompt (tap outside, Back) writes nothing and doesn't ask again this session
box2:onClose()
check(patches_now() == base and srv.record.ebookProgress == 0.05, "dismissing the prompt writes nothing")
prompts = prompt_count()
H.advance(60); reader:onResume(); H.advance(6)
check(prompt_count() == prompts, "not asked again for the same server position after Later")
-- ...but automatic pushes still leave it alone
H.advance(60); page = 62; reader:onSuspend()
check(patches_now() == base, "sleep after Later still doesn't overwrite")
-- the next session asks again
reopen(62)
check(prompt_count() == prompts + 1, "asked again the next time the book is opened")

-- "Use server": jumps and remembers; then reading on offline pushes without asking, days later
box2 = last_shown()
box2:press("ok")
check(seen() == 0.05, "using the server position remembers it")
H.advance(10 ^ 6); page = 45; reader:onCloseDocument(); reader:onReaderReady(); H.advance(1)
check(patches_now() == base + 1, "then reading ahead offline pushes without asking")

-- "Keep this device's position" writes it, so both agree again
srv:other_device{ ebookProgress = 0.1 }
reopen(45)
box2 = last_shown()
check(box2.other_buttons[1][1].text == "Keep this device's position", "keeping this device's position is its own button")
box2:press("Keep this device's position")
check(patches_now() == base + 2 and srv.record.ebookProgress == 0.45, "keep this device's position pushes it")

-- Automatic pushes never overwrite a position written elsewhere (e.g. you
-- read on to 80% on your phone, then wake this device and put it to sleep)
srv:other_device{ ebookProgress = 0.8 }
base = patches_now()
H.advance(60); page = 50; reader:onSuspend()
check(patches_now() == base and srv.record.ebookProgress == 0.8, "sleep doesn't overwrite it")
prompts = prompt_count()
H.advance(60)
for i = 1, 7 do page = page + 1; reader:onPageUpdate(page) end
H.advance(12)
check(patches_now() == base, "page-turn push doesn't overwrite it")
check(prompt_count() == prompts + 1 and last_shown().text:find("Server is ahead", 1, true), "asks while reading instead")
local open_box = last_shown()
H.advance(60)
for i = 1, 7 do page = page + 1; reader:onPageUpdate(page) end
H.advance(12)
reader:onResume(); H.advance(6)
check(prompt_count() == prompts + 1, "one prompt at a time: not stacked while one is open")
open_box:press("Keep this device's position")
check(patches_now() == base + 1 and srv.record.ebookProgress == page / 100, "keep resolves it")
-- a later conflict in the same session asks again
srv:other_device{ ebookProgress = 0.9 }
H.advance(60)
for i = 1, 7 do page = page + 1; reader:onPageUpdate(page) end
H.advance(12)
check(prompt_count() == prompts + 2, "a new conflict later in the session is asked about too")
last_shown():press("Keep this device's position")

-- not moved since the last sync: nothing to push
local after_keep = patches_now()
H.advance(60); reader:onSuspend()
check(patches_now() == after_keep, "position unchanged since the last sync: no push")

-- the push's reply is lost, but the server got it: the next push sees its own position
srv.after_patch = function() srv.patch_reply_lost = true end
local real_patch = H.routes["PATCH /api/me/progress/h5"]
H.routes["PATCH /api/me/progress/h5"] = function(body) real_patch(body); return { 504, nil, "Gateway Timeout" } end
H.advance(60); page = page + 1; local lost_at = page; reader:onSuspend()
H.routes["PATCH /api/me/progress/h5"] = real_patch; srv.after_patch = nil
check(srv.record.ebookProgress == lost_at / 100, "server stored the push whose reply was lost")
PS.backoff_until = 0
prompts = prompt_count()
H.advance(60)
for i = 1, 7 do reader:onPageUpdate(page) end   -- still on that page
H.advance(12)
check(prompt_count() == prompts, "server already holds this device's position: no prompt about our own push")
H.advance(60)
for i = 1, 7 do page = page + 1; reader:onPageUpdate(page) end
H.advance(12)
check(srv.record.ebookProgress == page / 100 and prompt_count() == prompts, "and automatic pushes carry on")

-- a page-count rounding gap (comics, short books) doesn't bring a prompt every time
local real_pct = ui.rolling.getLastPercent
srv:other_device{ ebookProgress = 0.523 }
reopen(page)
-- the jump lands on a page boundary, not exactly 52.3%
ui.rolling.getLastPercent = function() return 0.5 end
page = 50
last_shown():press("ok")
prompts = prompt_count()
local p_before = patches_now()
H.advance(60); reader:onCloseDocument(); reader:onReaderReady(); H.advance(1)
check(prompt_count() == prompts and patches_now() == p_before,
  "neither side moved since the jump: no prompt and no push for the rounding gap")
ui.rolling.getLastPercent = real_pct

-- a new link has no remembered state: ask, neutrally
BookMapping:setMapping(ui.document.file, "h5", 77, "HWFWM 5")
srv:other_device{ ebookProgress = 0.2 }
local before_new = patches_now()
reopen(60)
check(patches_now() == before_new and last_shown().text:find("Server is behind", 1, true)
  and not last_shown().text:find("changed elsewhere", 1, true), "new link: asks, neutrally, instead of pushing")
last_shown():onClose()
reader:onABSPullProgress()
check(last_shown().text and last_shown().text:find("Server is behind"), "manual pull still offers to go back after Later")

-- Wi-Fi off at sleep (Kobo turns it off before plugins hear of the sleep):
-- the position is sent when Wi-Fi reconnects
srv:other_device{ ebookProgress = 0.6 }
reopen(60)                                   -- in sync with the server
H.advance(60); page = 66
H.online = false; reader:onSuspend()
before_new = patches_now()
check(before_new == patches_now(), "nothing sent while Wi-Fi is off")
reader:onResume(); H.advance(6)
check(patches_now() == before_new, "waking before Wi-Fi is back: nothing yet")
H.online = true; reader:onNetworkConnected(); H.advance(2)
np, lastp = progress_requests("PATCH")
check(np == before_new + 1 and lastp.body == '{"ebookProgress":0.66}', "sent once Wi-Fi reconnects")
local gets = progress_requests("GET")
reader:onNetworkConnected(); H.advance(2)
check(patches_now() == before_new + 1 and progress_requests("GET") == gets,
  "a second reconnect right after doesn't check again")

-- a little offline reading (under 1%) is sent too, not taken as "in sync"
H.advance(60); page = 66; ui.rolling.getLastPercent = function() return 0.665 end
H.online = false; reader:onSuspend()
H.online = true; H.advance(60); reader:onNetworkConnected(); H.advance(2)
np, lastp = progress_requests("PATCH")
check(lastp.body == '{"ebookProgress":0.665}', "half a percent of offline reading is sent on reconnect: " .. lastp.body)
ui.rolling.getLastPercent = real_pct

-- the automatic check doesn't push behind an open prompt: read on, then
-- "Pull progress now" asks whether to go back to the server's position
local in_step = srv.record.ebookProgress
H.advance(60); page = 75; reader:onABSPullProgress()
local open_prompt = last_shown()
check(open_prompt.ok_text == "Use server" and open_prompt.text:find("Server is behind", 1, true), "manual pull asks")
local p_open = patches_now()
H.advance(60); reader:onNetworkConnected(); H.advance(2)
check(patches_now() == p_open, "reconnect check doesn't push while the prompt waits")
H.advance(60); reader:onSuspend()
check(patches_now() == p_open and srv.record.ebookProgress == in_step, "nor does sleep")
open_prompt:press("ok")
check(srv.record.ebookProgress == in_step and seen() == in_step, "use server: in step with what the server really holds")

-- a lost reply, then more reading: the server holding this device's own
-- position isn't taken as a change elsewhere
real_patch = H.routes["PATCH /api/me/progress/h5"]
H.routes["PATCH /api/me/progress/h5"] = function(body) real_patch(body); return { 504, nil, "Gateway Timeout" } end
H.advance(60); page = 55; reader:onSuspend()
H.routes["PATCH /api/me/progress/h5"] = real_patch
check(srv.record.ebookProgress == 0.55, "server stored the push whose reply was lost")
PS.backoff_until = 0
prompts = prompt_count()
H.advance(60); page = 58
for i = 1, 7 do reader:onPageUpdate(page) end
H.advance(12)
check(prompt_count() == prompts and srv.record.ebookProgress == 0.58, "read on after a lost reply: pushed, no prompt")

-- progress discarded on the server: not silently written back
srv.record = nil
H.advance(60); page = 60; reader:onSuspend()
check(srv.record == nil, "sleep doesn't write back a position removed on the server")
reopen(60)
local cleared = last_shown()
check(cleared.text and cleared.text:find("no longer has an ebook position", 1, true), "asks instead")
cleared:onClose()
check(srv.record == nil, "dismissing it writes nothing")
prompts = #H.shown
H.advance(60); reader:onResume(); H.advance(6)
check(#H.shown == prompts, "not asked again this session after Later")
-- Send, but the server is down: not asked again this session either
reopen(60)
srv.patch_fail = true
last_shown():press("ok")
srv.patch_fail = nil
PS.backoff_until = 0
prompts = #H.shown
H.advance(60); reader:onResume(); H.advance(6)
check(#H.shown == prompts, "Send failed: not asked again this session")
reopen(60)
last_shown():press("ok")
check(srv.record and srv.record.ebookProgress == 0.6, "choosing Send writes this device's position")

-- the item deleted on the server (or another server): asked once, then not
-- again, and no more requests about it this session
local saved_record = srv.record
srv.record = nil
local real_patch2 = H.routes["PATCH /api/me/progress/h5"]
H.routes["PATCH /api/me/progress/h5"] = { 404, nil, "Library item not found" }
reopen(60)
check(last_shown().text and last_shown().text:find("no longer has an ebook position", 1, true), "gone item: asked once")
last_shown():press("ok")
check(last_shown().text and last_shown().text:find("no longer on the server", 1, true), "Send says the book is gone")
check(seen() == nil, "the server says the item is gone: remembered state dropped")
local reqs = #H.requests
H.advance(60); page = 61
for i = 1, 7 do reader:onPageUpdate(page) end
H.advance(12); reader:onSuspend()
check(#H.requests == reqs, "no more requests about it this session")
H.advance(60); page = 62; reader:onResume(); H.advance(6)
H.advance(60); reader:onNetworkConnected(); H.advance(2)
check(#H.requests == reqs, "nor on waking or reconnecting")
-- linking it again (to an item that exists) syncs again in the same session
H.routes["PATCH /api/me/progress/h5"] = real_patch2
reader:linkToBook("h5", "HWFWM 5")
H.advance(60); page = 63
for i = 1, 7 do reader:onPageUpdate(page) end
H.advance(12)
check(#H.requests > reqs, "relinked: automatic sync runs again")
H.routes["PATCH /api/me/progress/h5"] = { 404, nil, "Library item not found" }
PS.backoff_until = 0
local shown_n = #H.shown
reopen(61)
check(#H.shown == shown_n or not (last_shown().text or ""):find("no longer has an ebook position", 1, true),
  "next session: not asked again")
H.routes["PATCH /api/me/progress/h5"] = real_patch2
srv.record = saved_record
BookMapping:setServerState(ui.document.file, saved_record.ebookProgress, saved_record.ebookProgress)
reopen(60)

-- the quiet push on open follows the push settings, not "auto-pull on open"
reader:saveSyncSetting("auto_pull_on_open", false)
H.advance(60); page = 64; H.online = false; reader:onSuspend(); H.online = true
H.advance(60); reader:onNetworkConnected(); H.advance(2)
check(srv.record.ebookProgress == 0.64, "auto-pull off: the missed sleep push is still sent on reconnect")
reader:saveSyncSetting("auto_pull_on_open", true)
reader:saveSyncSetting("auto_push_on_close", false); reader:saveSyncSetting("auto_push_on_page_turn", false)
reopen(70)
check(srv.record.ebookProgress == 0.64, "automatic pushes off: opening the book doesn't push")
reader:saveSyncSetting("auto_push_on_close", true); reader:saveSyncSetting("auto_push_on_page_turn", true)

-- automatic sync needs Wi-Fi, not internet: isOnline (an internet lookup) isn't used
local NM = require("ui/network/manager")
local real_isOnline = NM.isOnline
NM.isOnline = function() return false end
PS.backoff_until = 0
check(PS:canAutoSync(), "connected to Wi-Fi without internet still syncs")
NM.isOnline = real_isOnline

do
-- a fresh start, in step at 60%
local file10 = ui.document.file
page = 60; PS.backoff_until = 0
srv:other_device{ ebookProgress = 0.6 }
BookMapping:setServerState(file10, 0.6, 0.6)
reopen(60)

-- "Keep this device's position" after the prompt waited while the server
-- moved on (left open overnight, read on elsewhere): asks again, no overwrite
srv:other_device{ ebookProgress = 0.3 }
reopen(60)
local stale = last_shown()
check(stale.ok_text == "Use server" and stale.text:find("(30%)", 1, true), "asks about the server position")
srv:other_device{ ebookProgress = 0.9 }
base = patches_now()
stale:press("Keep this device's position")
check(patches_now() == base and srv.record.ebookProgress == 0.9, "keep after the server moved meanwhile: not overwritten")
check(last_shown() ~= stale and last_shown().ok_text == "Use server" and last_shown().text:find("(90%)", 1, true),
  "asked again with what the server holds now")
last_shown():press("Keep this device's position")
check(srv.record.ebookProgress == 0.6, "keeping it then writes")
-- the server can't be read when you answer: nothing written, asked again later
srv:other_device{ ebookProgress = 0.3 }
reopen(60)
srv.get_fail = true
last_shown():press("Keep this device's position")
srv.get_fail = nil; PS.backoff_until = 0
check(srv.record.ebookProgress == 0.3 and last_shown().text:find("Could not send", 1, true),
  "keep while the server can't be read: nothing written, says so")
page = 60; reopen(60); last_shown():press("Keep this device's position")
check(srv.record.ebookProgress == 0.6, "in step after keeping")

-- "Later" while reading holds for later page turns too
srv:other_device{ ebookProgress = 0.2 }
H.advance(60)
for i = 1, 7 do page = page + 1; reader:onPageUpdate(page) end
H.advance(12)
local pt = last_shown()
check(pt.ok_text == "Use server" and pt.text:find("(20%)", 1, true), "page-turn push asks about the change")
pt:onClose()
prompts = prompt_count()
H.advance(60)
for i = 1, 7 do page = page + 1; reader:onPageUpdate(page) end
H.advance(12)
check(prompt_count() == prompts, "Later while reading: not asked again about that position on the next page turns")
page = 60; reopen(60); last_shown():press("Keep this device's position")
check(srv.record.ebookProgress == 0.6, "in step again")

-- auto-pull on open off, only push on close: a conflict would leave the
-- position unsent forever, so it is asked about anyway when there's one to send
reader:saveSyncSetting("auto_pull_on_open", false); reader:saveSyncSetting("auto_push_on_page_turn", false)
srv:other_device{ ebookProgress = 0.95 }
H.advance(60); page = 62; reader:onSuspend()
check(srv.record.ebookProgress == 0.95, "sleep leaves the other device's position")
prompts = prompt_count()
reopen(62)
check(prompt_count() == prompts + 1, "auto-pull off, but a push is waiting on it: asked on open")
last_shown():press("Keep this device's position")
check(srv.record.ebookProgress == 0.62, "and keeping it sends it")
srv:other_device{ ebookProgress = 0.97 }
prompts = prompt_count()
reopen(62)
check(prompt_count() == prompts, "auto-pull off and nothing to send: not asked")
reader:saveSyncSetting("auto_pull_on_open", true); reader:saveSyncSetting("auto_push_on_page_turn", true)
srv:other_device{ ebookProgress = 0.62 }
BookMapping:setServerState(file10, 0.62, 0.62)

-- a check that fails right after waking (network not really up yet)
-- doesn't hold off the one when Wi-Fi connects
H.advance(60); page = 64
H.online = false; reader:onSuspend(); H.online = true
srv.get_fail = true
reader:onResume(); H.advance(6)
srv.get_fail = nil
reader:onNetworkConnected(); H.advance(2)
check(srv.record.ebookProgress == 0.64, "the wake check failed; the reconnect check still sends the position")
-- a failure that isn't recent still pauses: an unreachable server isn't
-- tried on every reconnect
H.advance(60); page = 65
H.online = false; reader:onSuspend(); H.online = true
srv.get_fail = true
reader:onResume(); H.advance(6)
srv.get_fail = nil
local gets_paused = progress_requests("GET")
H.advance(120); reader:onNetworkConnected(); H.advance(2)
check(progress_requests("GET") == gets_paused and srv.record.ebookProgress == 0.64,
  "an older failure: reconnecting doesn't retry before the pause ends")
PS.backoff_until = 0
H.advance(60); reader:onNetworkConnected(); H.advance(2)
check(srv.record.ebookProgress == 0.65, "sent once the pause is over")
page = 64; srv:other_device{ ebookProgress = 0.64 }; BookMapping:setServerState(file10, 0.64, 0.64)

-- a long book: a few pages apart is not "in sync", even under 1%
total = 1000; page = 640
srv:other_device{ ebookProgress = 0.645 }
reader:onABSPullProgress()
check(last_shown().ok_text == "Use server" and last_shown().text:find("Server is ahead", 1, true),
  "5 pages behind in a 1000-page book: pull offers to move, not \"already in sync\"")
last_shown():press("ok")
check(reader_events[#reader_events].name == "GotoPercent" and reader_events[#reader_events].arg == 64.5, "and moves there")
page = 645
srv:other_device{ ebookProgress = 0.6453 }
reader:onABSPullProgress()
check(last_shown().text == "Progress is already in sync.", "under a page apart: in sync")
total = 100; page = 64
srv:other_device{ ebookProgress = 0.64 }; BookMapping:setServerState(file10, 0.64, 0.64)

-- "Pull progress now" with nothing on the server offers to send
srv.record = nil
BookMapping:setServerState(file10, nil, nil)
reader:onABSPullProgress()
check(last_shown().ok_text == "Send" and last_shown().text:find("has no ebook position for this book yet", 1, true),
  "manual pull with no server position offers to send this device's")
last_shown():press("ok")
check(srv.record and srv.record.ebookProgress == 0.64, "and Send writes it")

-- the existence check can't reach the server: no prompt, nothing marked gone
H.routes["GET /api/items/h5"] = { 500, nil, "err" }
srv.record = nil
local shown_before_err = #H.shown
reopen(64)
check(#H.shown == shown_before_err and not PS.item_gone, "can't tell whether the book exists: quiet, not marked gone")
PS.backoff_until = 0
H.routes["GET /api/items/h5"] = { 200, { id = "h5" } }
-- a deleted book: found out before asking about a "discarded" position
H.routes["GET /api/items/h5"] = { 404, nil, "Not Found" }
srv.record = nil
local shown_before_gone = #H.shown
reopen(64)
local asked_cleared = false
for i = shown_before_gone + 1, #H.shown do
  if (H.shown[i].text or ""):find("no longer has an ebook position", 1, true) then asked_cleared = true end
end
check(not asked_cleared and (last_shown().text or ""):find("no longer on the server", 1, true),
  "deleted book: says so, instead of asking about a discarded position")
check(PS.item_gone and seen() == nil, "and stops syncing it")
H.routes["GET /api/items/h5"] = { 200, { id = "h5" } }
srv:other_device{ ebookProgress = 0.64 }
BookMapping:setServerState(file10, 0.64, 0.64)
reopen(64)
end

-- 11. Error kinds: refused connection and missing config ---------------------
local Api2 = require("audiobookshelf/audiobookshelfapi")
H.refuse = true
local r, e = Api2:get("/api/libraries")
check(r == nil and e == "network_error", "refused connection is a network error: " .. tostring(e))
local tok = require("audiobookshelf/settings"):read("token")
require("audiobookshelf/settings"):save("token", "")
r, e = Api2:get("/api/libraries")
check(r == nil and e == "not_configured", "missing config is reported as not_configured: " .. tostring(e))
require("audiobookshelf/settings"):save("token", tok)
H.refuse = nil
local Settings2 = require("audiobookshelf/settings")
local saved_token = Settings2:read("token")
Settings2:save("token", "")
PS.backoff_until = 0
PS:pushProgress(true)
check(PS.backoff_until == 0, "missing config does not start the failure back-off")
Settings2:save("token", saved_token)

-- 12. Links follow a moved or renamed book -------------------------------------
local orig = settings_dir .. "/moved-a.epub"
local f = io.open(orig, "wb"); f:write(string.rep("a", 3000)); f:close()
BookMapping:setMapping(orig, "ma", 5, "Moved A")
local new_path = settings_dir .. "/renamed-a.epub"
os.rename(orig, new_path)
local m = BookMapping:getMapping(new_path)
check(m and m.library_item_id == "ma", "link found after the book was renamed")
check(BookMapping:getAllMappings()[orig] == nil, "old path's link removed once the file is gone")
check(BookMapping:getMapping(settings_dir .. "/missing.epub") == nil, "unknown file has no link")

-- a copy of a linked book (original still there) is not linked, so
-- unlinking a copy stays unlinked
local copy = settings_dir .. "/copy-a.epub"
f = io.open(copy, "wb"); f:write(string.rep("a", 3000)); f:close()
check(BookMapping:getMapping(copy) == nil, "copy of a linked book, original still present: not linked")
BookMapping:setMapping(copy, "ma", 5, "Moved A")
BookMapping:removeMapping(copy)
check(BookMapping:getMapping(copy) == nil, "unlinking a copy is not undone by the fingerprint")

-- KOReader samples the file, so a different book (differs at the start) is
-- not mistaken for a moved one
local other = settings_dir .. "/other.epub"
f = io.open(other, "wb"); f:write(string.rep("b", 3000)); f:close()
os.remove(new_path)
check(BookMapping:getMapping(other) == nil, "different contents: no link")
do
-- too small to tell books apart: a moved file under 1 KiB isn't followed
local small = settings_dir .. "/small.epub"
f = io.open(small, "wb"); f:write(string.rep("s", 500)); f:close()
BookMapping:setMapping(small, "sm", 1, "Small")
os.rename(small, settings_dir .. "/small-moved.epub")
check(BookMapping:getMapping(settings_dir .. "/small-moved.epub") == nil, "a file under 1 KiB is not followed")
os.remove(settings_dir .. "/small-moved.epub")
-- KOReader's fingerprint samples the file: same samples, different size is
-- a different file
local sized = settings_dir .. "/sized.epub"
f = io.open(sized, "wb"); f:write(string.rep("z", 3000)); f:close()
BookMapping:setMapping(sized, "sz", 2, "Sized")
local grown = settings_dir .. "/sized-grown.epub"
os.rename(sized, grown); f = io.open(grown, "ab"); f:write(string.rep("z", 100)); f:close()
check(BookMapping:getMapping(grown) == nil, "same fingerprint but a different size: not followed")
os.remove(grown)
end

-- the file changed in place (Calibre re-sending it after a metadata edit,
-- kepubify): same book, link kept, fingerprint refreshed so a later move works
local resent = settings_dir .. "/resent.epub"
f = io.open(resent, "wb"); f:write(string.rep("s", 3000)); f:close()
BookMapping:setMapping(resent, "rs", nil, "Resent")
f = io.open(resent, "wb"); f:write(string.rep("t", 3000)); f:close()
check(BookMapping:getMapping(resent).md5 == "md5:" .. string.rep("s", 1024) .. "|" .. string.rep("s", 1024),
  "plain lookups don't read the file")
check(BookMapping:getMapping(resent, true) and BookMapping:getMapping(resent).library_item_id == "rs",
  "a file changed in place keeps its link")
local resent_moved = settings_dir .. "/resent-moved.epub"
os.rename(resent, resent_moved)
check(BookMapping:getMapping(resent_moved) and BookMapping:getMapping(resent_moved).library_item_id == "rs",
  "and is still found after moving it, by its new fingerprint")
os.remove(resent_moved)
-- a PDF can change in place (highlights written into it): still the same book
local pdf = settings_dir .. "/annotated.pdf"
f = io.open(pdf, "wb"); f:write(string.rep("p", 3000)); f:close()
BookMapping:setMapping(pdf, "pd", nil, "PDF")
f = io.open(pdf, "wb"); f:write(string.rep("q", 3000)); f:close()
check(BookMapping:getMapping(pdf, true) and BookMapping:getMapping(pdf).md5 == "md5:" .. string.rep("q", 1024) .. "|" .. string.rep("q", 1024),
  "an edited PDF keeps its link, with the new fingerprint")
-- a linked book on a card that isn't mounted keeps its link: a copy elsewhere doesn't take it
local card = "/nonexistent-card/books/c.epub"
local copy_c = settings_dir .. "/c-copy.epub"
f = io.open(copy_c, "wb"); f:write(string.rep("k", 3000)); f:close()
BookMapping:setMapping(copy_c, "cc", nil, "C")
local all = BookMapping:getAllMappings(); all[card] = all[copy_c]; all[copy_c] = nil; BookMapping:save(all)
check(BookMapping:getMapping(copy_c) == nil and BookMapping:getAllMappings()[card] ~= nil,
  "link of a book whose folder is missing (card not mounted) is not moved")
-- a renamed folder: its books keep their links (the storage is still there)
local old_dir, new_dir = settings_dir .. "/Old Folder", settings_dir .. "/New Folder"
os.execute("mkdir -p '" .. old_dir .. "'")
f = io.open(old_dir .. "/in-folder.epub", "wb"); f:write(string.rep("r", 3000)); f:close()
BookMapping:setMapping(old_dir .. "/in-folder.epub", "rf", nil, "In folder")
os.rename(old_dir, new_dir)
check(BookMapping:getMapping(new_dir .. "/in-folder.epub") and BookMapping:getMapping(new_dir .. "/in-folder.epub").library_item_id == "rf",
  "renaming the folder keeps the link")
os.execute("rm -rf '" .. new_dir .. "'")

-- a moved book keeps no reading state: it may open elsewhere (its sidecar
-- stayed behind), so the next sync asks instead of pushing
local mv_a, mv_b = settings_dir .. "/mv-a.epub", settings_dir .. "/mv-b.epub"
f = io.open(mv_a, "wb"); f:write(string.rep("v", 3000)); f:close()
BookMapping:setMapping(mv_a, "mv", nil, "Moved")
BookMapping:setServerState(mv_a, 0.45, 0.45)
BookMapping:setMetadataApplied(mv_a, { title = "Moved" })
os.rename(mv_a, mv_b)
local moved = BookMapping:getMapping(mv_b)
check(moved and moved.library_item_id == "mv" and moved.server_percent == nil and moved.synced_percent == nil,
  "moved link: sync state cleared")
check(moved.metadata_applied == nil, "moved without its custom metadata: the plugin's metadata record is cleared too")
-- moved with its custom metadata but not its cover: only the cover record goes
local cv_a, cv_b = settings_dir .. "/cv-a.epub", settings_dir .. "/cv-b.epub"
f = io.open(cv_a, "wb"); f:write(string.rep("c", 3000)); f:close()
BookMapping:setMapping(cv_a, "cv", nil, "Cover")
BookMapping:setMetadataApplied(cv_a, { title = "Cover" }); BookMapping:setCoverApplied(cv_a, "print")
os.rename(cv_a, cv_b)
os.execute("mkdir -p '" .. H.sdr(cv_b) .. "'")
f = io.open(H.sdr(cv_b) .. "/custom_metadata.lua", "w"); f:write("return {}"); f:close()
local cv = BookMapping:getMapping(cv_b)
check(cv and cv.metadata_applied and cv.cover_applied == nil, "moved without its cover: cover record cleared, metadata kept")
os.remove(cv_b); os.execute("rm -rf '" .. H.sdr(cv_b) .. "'")
-- changed in place: link kept, sync state cleared
BookMapping:setServerState(mv_b, 0.3, 0.3)
f = io.open(mv_b, "wb"); f:write(string.rep("w", 3000)); f:close()
local changed_in_place = BookMapping:getMapping(mv_b, true)
check(changed_in_place.library_item_id == "mv" and changed_in_place.server_percent == nil, "changed in place: sync state cleared")
os.remove(mv_b)

-- unlinking stays unlinked even when an older link to the same file (now missing) exists
local un_a, un_b = settings_dir .. "/un-a.epub", settings_dir .. "/un-b.epub"
f = io.open(un_a, "wb"); f:write(string.rep("u", 3000)); f:close()
BookMapping:setMapping(un_a, "un", nil, "Unlinked")
os.remove(un_a)
f = io.open(un_b, "wb"); f:write(string.rep("u", 3000)); f:close()
BookMapping:setMapping(un_b, "un", nil, "Unlinked")
BookMapping:removeMapping(un_b)
check(BookMapping:getMapping(un_b) == nil and BookMapping:getAllMappings()[un_a] == nil,
  "unlinking also drops a stale link to the same file, so it doesn't come back")
-- two missing links with the same fingerprint: ambiguous, neither moves
local tw_a, tw_b, tw_c = settings_dir .. "/tw-a.epub", settings_dir .. "/tw-b.epub", settings_dir .. "/tw-c.epub"
for _i, p in ipairs{ tw_a, tw_b } do f = io.open(p, "wb"); f:write(string.rep("z", 3000)); f:close() end
BookMapping:setMapping(tw_a, "t1", nil, "T1"); BookMapping:setMapping(tw_b, "t2", nil, "T2")
os.remove(tw_a); os.remove(tw_b)
f = io.open(tw_c, "wb"); f:write(string.rep("z", 3000)); f:close()
check(BookMapping:getMapping(tw_c) == nil, "two possible old links: neither is moved")
os.remove(tw_c)
-- tiny files all share a fingerprint: never moved by it
local tiny_a, tiny_b = settings_dir .. "/tiny-a.epub", settings_dir .. "/tiny-b.epub"
f = io.open(tiny_a, "wb"); f:write("a"); f:close()
BookMapping:setMapping(tiny_a, "ty", nil, "Tiny"); os.remove(tiny_a)
f = io.open(tiny_b, "wb"); f:write("b"); f:close()
check(BookMapping:getMapping(tiny_b) == nil, "tiny file: not matched by fingerprint")
os.remove(tiny_b)
-- an empty mount point (card not inserted on Kobo/PocketBook) counts as missing storage
BookMapping.MOUNT_PARENTS[settings_dir] = true    -- settings_dir plays /mnt
local mnt = settings_dir .. "/fake-sd"
os.execute("mkdir -p '" .. mnt .. "/Books'")
local on_card, copy_e = mnt .. "/Books/e.epub", settings_dir .. "/e-copy.epub"
f = io.open(on_card, "wb"); f:write(string.rep("e", 3000)); f:close()
BookMapping:setMapping(on_card, "ec", nil, "E")
os.execute("rm -rf '" .. mnt .. "/Books'")          -- card removed: mount point left empty
f = io.open(copy_e, "wb"); f:write(string.rep("e", 3000)); f:close()
check(BookMapping:getMapping(copy_e) == nil and BookMapping:getAllMappings()[on_card] ~= nil,
  "empty mount point: the card's link is not moved to a copy")
-- unlinking a copy keeps the card's link: its book is only out of reach
BookMapping:setMapping(copy_e, "ec", nil, "E")
BookMapping:removeMapping(copy_e)
check(BookMapping:getAllMappings()[on_card] ~= nil, "unlinking a copy keeps the link of the book on the missing card")
os.remove(copy_e); os.execute("rm -rf '" .. mnt .. "'")
BookMapping.MOUNT_PARENTS[settings_dir] = nil
-- an ordinary folder left empty by moving its only book out: the link follows
local only_dir = settings_dir .. "/Author Name"
os.execute("mkdir -p '" .. only_dir .. "'")
f = io.open(only_dir .. "/only.epub", "wb"); f:write(string.rep("o", 3000)); f:close()
BookMapping:setMapping(only_dir .. "/only.epub", "oo", nil, "Only")
os.rename(only_dir .. "/only.epub", settings_dir .. "/only.epub")
check(BookMapping:getMapping(settings_dir .. "/only.epub") and BookMapping:getMapping(settings_dir .. "/only.epub").library_item_id == "oo",
  "moving a folder's only book out: the link follows")
os.remove(settings_dir .. "/only.epub"); os.execute("rm -rf '" .. only_dir .. "'")
-- unlinking and linking again: the plugin's metadata record is kept
local rl = settings_dir .. "/relink.epub"
f = io.open(rl, "wb"); f:write(string.rep("l", 3000)); f:close()
BookMapping:setMapping(rl, "rl", nil, "Relink"); BookMapping:setMetadataApplied(rl, { title = "Relink" })
BookMapping:setCoverApplied(rl, "print")
os.execute("mkdir -p '" .. H.sdr(rl) .. "'")
f = io.open(H.sdr(rl) .. "/custom_metadata.lua", "w"); f:write("return {}"); f:close()
BookMapping:removeMapping(rl); BookMapping:setMapping(rl, "rl", nil, "Relink")
check(BookMapping:getMapping(rl).metadata_applied and BookMapping:getMapping(rl).metadata_applied.title == "Relink",
  "relinking keeps the record of what the plugin wrote")
check(BookMapping:getMapping(rl).cover_applied == nil, "but not of a cover the sidecar no longer has")
-- the file deleted with its sidecar and downloaded again: nothing stale comes back
os.execute("rm -rf '" .. H.sdr(rl) .. "'")
BookMapping:linkDownload(rl, true, "rl", nil, "Relink")
check(BookMapping:getMapping(rl).metadata_applied == nil, "downloaded again without its sidecar: no stale metadata record")
os.remove(rl)
-- a remembered state is always replaced whole: a stale attempt doesn't linger
local st = settings_dir .. "/state.epub"
f = io.open(st, "wb"); f:write(string.rep("q", 3000)); f:close()
BookMapping:setMapping(st, "st", nil, "State")
BookMapping:setServerState(st, 0.5, 0.5); BookMapping:setAttemptedPercent(st, 0.6); BookMapping:setServerState(st, 0.5, 0.5)
check(BookMapping:getMapping(st).attempted_percent == nil, "setting the state clears a failed attempt")
os.remove(st)

-- downloads through the plugin: the main file is linked (replacing a link
-- to another item, keeping the plugin's metadata record); another file
-- saved over a linked book removes that link
local dl = settings_dir .. "/dl.epub"
f = io.open(dl, "wb"); f:write(string.rep("d", 3000)); f:close()
BookMapping:setMapping(dl, "old-item", nil, "Old")
BookMapping:setMetadataApplied(dl, { title = "Old" })
os.execute("mkdir -p '" .. H.sdr(dl) .. "'")   -- its sidecar keeps the plugin's metadata
f = io.open(H.sdr(dl) .. "/custom_metadata.lua", "w"); f:write("return {}"); f:close()
BookMapping:linkDownload(dl, true, "new-item", 5, "New")
check(BookMapping:getMapping(dl).library_item_id == "new-item" and BookMapping:getMapping(dl).metadata_applied.title == "Old",
  "primary download over a link: relinked, plugin's metadata record kept")
BookMapping:linkDownload(dl, false, "new-item", 6, "Extra")
check(BookMapping:getMapping(dl) == nil, "non-main file over a linked book: link removed")
os.remove(dl)

-- 13. Selecting several books and downloading them together --------------------
H.routes["GET /api/libraries"] = { 200, { libraries = { { name = "Books", id = "L1" } } } }
H.routes["GET /api/me"] = { 200, { mediaProgress = {} } }
H.routes["GET /api/libraries/L1/items"] = { 200, { results = {
  item("s1", "Saga 1", "A", "Saga #1"), item("s2", "Saga 2", "A", "Saga #2"),
  item("p", "Plain", "B", nil), item("q", "Other", "C", nil), item("z", "Audio Only", "D", nil),
} } }
H.menu_closed = nil
local b4 = Browser:new{}
b4:onMenuSelect(b4.item_table[1])
check(b4.item_table[1].type == "series", "library opened for selection")
b4:onMenuHold(b4.item_table[1])
local dlg = last_shown()
check(dlg.buttons[1][1].text == "Select all 2 books in this series", "hold on a series offers to select it")
dlg.buttons[1][1].callback()
check(#b4.selected_order == 2, "series selected")
b4:onMenuHold(b4.item_table[2])
last_shown().buttons[1][1].callback()
check(b4.item_table[2].mandatory == "✓" and b4.item_table[2].bold, "selected book is marked")
local shown_n2 = #H.shown
b4:onMenuSelect(b4.item_table[3])
check(#H.shown == shown_n2 and b4:isSelected("q"), "tap while selecting adds a book instead of opening it")
b4:onMenuSelect(b4.item_table[3])
check(not b4:isSelected("q") and b4.item_table[3].mandatory == nil, "tap again removes it")
b4:onMenuSelect(b4.item_table[3])
b4:onMenuSelect(b4.item_table[4])
check(#b4.selected_order == 5, "five selected")
b4:onMenuSelect(b4.item_table[1])
check(b4.level == "series" and b4.item_table[1].mandatory == "✓", "marks shown inside a series too")
b4:onClose()

local dl_dir = settings_dir .. "/dl"
os.execute("mkdir -p '" .. dl_dir .. "'")
local ef = function(id, name) return { 200, { id = id, media = { metadata = { title = id }, ebookFile = { ino = "i" .. id, metadata = { filename = name } } } } } end
H.routes["GET /api/items/s1"] = ef("s1", "saga1.epub")
H.routes["GET /api/items/s2"] = ef("s2", "saga2.epub")
H.routes["GET /api/items/p"] = ef("p", "plain.epub")
H.routes["GET /api/items/q"] = { 500, nil, "err" }
H.routes["GET /api/items/z"] = { 200, { id = "z", media = { metadata = { title = "Audio Only" } } } }
H.routes["GET /api/items/s1/file/is1/download"] = { 200, nil, "saga one" }
H.routes["GET /api/items/s2/file/is2/download"] = { 200, nil, "saga two" }
H.routes["GET /api/items/p/file/ip/download"] = { 200, nil, "plain new" }
local pf = io.open(dl_dir .. "/plain.epub", "wb"); pf:write("plain old"); pf:close()

-- confirm dialog: shows the count and folder; Choose folder changes it
b4:confirmDownloadSelected()
local cd = last_shown()
check(cd.title:find("Download 5 books", 1, true), "confirm dialog shows the count: " .. cd.title)
cd.buttons[1][1].callback()
H.choose_dir(dl_dir)
check(require("audiobookshelf/settings"):read("download_dir") == dl_dir, "chosen folder remembered")
local online_before = H.ran_when_online or 0
cd.buttons[2][2].callback(); H.advance(0)
check((H.ran_when_online or 0) == online_before + 1, "batch download turns Wi-Fi on first")
local res = b4.download_result
check(#res.downloaded == 2 and #res.name_taken == 1 and #res.no_ebook == 1 and #res.failed == 1,
  "downloads, reports an unlinked same-named file, missing ebook and failures")
check(slurp(dl_dir .. "/saga1.epub") == "saga one" and slurp(dl_dir .. "/plain.epub") == "plain old",
  "files saved; existing file not overwritten")
check(BookMapping:getMapping(dl_dir .. "/saga2.epub").library_item_id == "s2", "downloaded books linked for sync")
check(last_shown().text:find("Downloaded 2 of 5 books", 1, true) and last_shown().text:find("same name", 1, true),
  "summary shown: " .. last_shown().text)
check(#b4.selected_order == 1 and b4:isSelected("q"), "only the failed book stays selected for a retry")

-- BatchDownload directly: same book again, and two books sharing a filename
local BD = require("audiobookshelf/batchdownload")
H.routes["GET /api/items/v2"] = ef("v2", "saga1.epub")
H.routes["GET /api/items/v2/file/iv2/download"] = { 200, nil, "another volume" }
local r2 = BD.run({ { id = "s1", title = "Saga 1" }, { id = "v2", title = "Other Saga 1" } }, dl_dir)
check(#r2.skipped == 1 and r2.skipped[1].id == "s1", "same book already downloaded and linked: skipped")
check(#r2.downloaded == 1 and slurp(dl_dir .. "/saga1 (2).epub") == "another volume"
  and BookMapping:getMapping(dl_dir .. "/saga1 (2).epub").library_item_id == "v2",
  "different book with a taken filename: saved and linked as 'name (2).ext'")
r2 = BD.run({ { id = "v2", title = "Other Saga 1" } }, dl_dir)
check(#r2.skipped == 1, "and found again there on the next run, not downloaded a third time")

-- no filename from the server: title with a "/" is made safe
H.routes["GET /api/items/t"] = { 200, { id = "t", media = { metadata = { title = "AC/DC" }, ebookFile = { ino = "it", ebookFormat = "epub" } } } }
H.routes["GET /api/items/t/file/it/download"] = { 200, nil, "rock" }
r2 = BD.run({ { id = "t", title = "AC/DC" } }, dl_dir)
check(#r2.downloaded == 1 and slurp(dl_dir .. "/AC_DC.epub") == "rock", "unsafe title becomes a safe filename")
-- a long title is cut, keeping the extension
local long = string.rep("x", 300)
H.routes["GET /api/items/lg"] = { 200, { id = "lg", media = { metadata = { title = long }, ebookFile = { ino = "ilg", ebookFormat = "epub" } } } }
H.routes["GET /api/items/lg/file/ilg/download"] = { 200, nil, "long" }
r2 = BD.run({ { id = "lg", title = long } }, dl_dir)
check(#r2.downloaded == 1 and slurp(dl_dir .. "/" .. string.rep("x", 225) .. ".epub") == "long", "long title cut to 230 bytes")
-- download failing at the file request
H.routes["GET /api/items/fd"] = ef("fd", "fails.epub")
H.routes["GET /api/items/fd/file/ifd/download"] = { 503, nil, "busy" }
r2 = BD.run({ { id = "fd", title = "Fails" } }, dl_dir)
check(#r2.failed == 1 and slurp(dl_dir .. "/fails.epub") == nil and slurp(dl_dir .. "/fails.epub.part") == nil,
  "failed file request: reported, nothing left behind")

-- a long result list scrolls instead of shrinking the font
local many = {}
for i = 1, 15 do
  local id = "f" .. i
  H.routes["GET /api/items/" .. id] = { 500, nil, "err" }
  many[#many+1] = { id = id, title = "Failing " .. i }
end
b4:downloadSelected(many, dl_dir); H.advance(0)
check(last_shown().title == "Download finished" and last_shown().text:find("Failing 15", 1, true),
  "long download summary shown in a scrolling viewer")
b4:clearSelection()

-- selection menu: select all in list, clear selection
b4:clearSelection(); b4:refreshList()
b4:onMenuHold(b4.item_table[2])
local menu = last_shown()
check(#menu.buttons == 2, "no download or clear buttons with nothing selected")
menu.buttons[2][1].callback()
check(#b4.selected_order == 5, "select all books in this list, series included")
check(b4.shown_title == "Books", "refreshing keeps the list title")
b4:onMenuHold(b4.item_table[2])
menu = last_shown()
check(menu.title == "5 selected" and menu.buttons[3][2].text == "Download 5 selected", "menu shows the count")
menu.buttons[3][1].callback()
check(#b4.selected_order == 0 and b4.item_table[2].mandatory == nil, "clear selection removes all marks")

-- 14. Linking books in a folder ----------------------------------------------------
local AL = require("audiobookshelf/autolink")
check(AL.norm("The Name of the Wind (Kingkiller #1)") == "name of the wind", "titles compared without article, brackets, case")
check(AL.norm("Carl's Doomsday: Scenario!") == "carl s doomsday scenario", "punctuation ignored")

local lib = settings_dir .. "/library"
local function put(rel, data)
  local path = lib .. "/" .. rel
  os.execute("mkdir -p '" .. path:match("^(.*)/") .. "'")
  local fh = io.open(path, "wb"); fh:write(data or string.rep("x", 400)); fh:close()
  return path
end
local p_anathem = put("Neal Stephenson - Anathem.epub")
local p_blind = put("blindsight.epub"); H.doc_props[p_blind] = { title = "Blindsight", authors = "Watts, Peter" }
local p_dune = put("Dune.epub", string.rep("d", 777))
local p_cot = put("Children of Time.epub", string.rep("c", 500))
local p_notes = put("random notes.pdf")
local p_linked = put("already.epub"); BookMapping:setMapping(p_linked, "al", nil, "Already")
local p_wind = put("sub/The Name of the Wind (Kingkiller Chronicle #1).epub")
H.doc_props[p_wind] = { title = "The Name of the Wind", authors = "Patrick Rothfuss" }
local p_mist = put("mistborn.epub", string.rep("m", 900))
H.doc_props[p_mist] = { title = "Mistborn: The Final Empire", authors = "Brandon Sanderson" }
put("sub/book.sdr/metadata.epub.lua"); put("sub/book.sdr/inside.epub"); put(".hidden/h.epub"); put("readme.txt")

local function cat(id, title, author, ebook)
  return { id = id, media = { metadata = { title = title, authorName = author }, ebookFile = ebook } }
end
H.routes["GET /api/libraries"] = { 200, { libraries = { { name = "Books", id = "L1", mediaType = "book" },
  { name = "Pods", id = "P1", mediaType = "podcast" } } } }
H.routes["GET /api/libraries/L1/items"] = { 200, { results = {
  cat("an", "Anathem", "Neal Stephenson"),
  cat("bs", "Blindsight", "Peter Watts"),
  cat("du1", "Dune", "Frank Herbert"), cat("du2", "Dune", "Someone Else"),
  cat("ct", "Children of Time", "Adrian Tchaikovsky"),
  cat("nw", "The Name of the Wind", "Patrick Rothfuss"),
  -- same series and author, different book: shares only "Mistborn"
  cat("wa", "Mistborn: The Well of Ascension", "Brandon Sanderson"),
  cat("dn", "Dune Messiah", "Frank Herbert"),
} } }
H.routes["GET /api/libraries/P1/items"] = { 500, nil, "podcast library must not be fetched" }
H.routes["GET /api/items/du1"] = { 200, { id = "du1", media = { ebookFile = { metadata = { filename = "Dune.epub", size = 777 } } } } }
H.routes["GET /api/items/du2"] = { 200, { id = "du2", media = { ebookFile = { metadata = { filename = "other.epub", size = 5 } } } } }
H.routes["GET /api/items/ct"] = { 200, { id = "ct", media = { ebookFile = { metadata = { filename = "cot.epub", size = 1 } } } } }
H.routes["GET /api/items/wa"] = { 200, { id = "wa", media = { ebookFile = { metadata = { filename = "wa.epub", size = 2 } } } } }

local files = AL.listBooks(lib)
local names = {}
for _, fp in ipairs(files) do names[#names+1] = fp:sub(#lib + 2) end
check(#files == 8, "scan finds ebooks in subfolders, skips .sdr, hidden folders and other files: " .. table.concat(names, ", "))

local res14 = AL.scan(lib)
local function ids(list) local t = {} for _, m in ipairs(list) do t[#t+1] = (m.entry and m.entry.id or "") .. "@" .. m.info.filename end table.sort(t) return table.concat(t, " ") end
check(res14.already == 1, "already linked book counted, not rematched")
check(ids(res14.matched) == "an@Neal Stephenson - Anathem.epub bs@blindsight.epub du1@Dune.epub nw@The Name of the Wind (Kingkiller Chronicle #1).epub",
  "matched: author+title from filename, from KOReader's metadata, and the server file's name/size breaks a tie: " .. ids(res14.matched))
check(#res14.possible == 2 and res14.possible[1].info.filename == "Children of Time.epub"
  and res14.possible[1].candidates[1].id == "ct", "title only, nothing to confirm it: offered, not linked")
check(res14.possible[2].info.filename == "mistborn.epub" and res14.possible[2].candidates[1].id == "wa",
  "same series and author but a different book: only offered, not a sure match")
check(AL.match({ filename = "Brandon Sanderson - Mistborn.epub" },
  { AL.catalogEntry(cat("fe", "Mistborn: The Final Empire", "Brandon Sanderson")) }) == "possible",
  "a filename naming only the series title is not a sure match either")
-- a symlink loop doesn't make the scan run forever, and each book is listed once
local loop_dir = settings_dir .. "/looped"
os.execute("mkdir -p '" .. loop_dir .. "/sub' && ln -sfn '" .. loop_dir .. "' '" .. loop_dir .. "/sub/back'")
f = io.open(loop_dir .. "/sub/once.epub", "wb"); f:write("x"); f:close()
local loop_files = AL.listBooks(loop_dir)
check(#loop_files == 1, "symlink loop: scan ends, book listed once (" .. #loop_files .. ")")
os.execute("rm -rf '" .. loop_dir .. "'")

-- only surnames agree: a shared first name or particle isn't enough
local function sure(info, author) return AL.match(info, { AL.catalogEntry(cat("x", "The Rift", author)) }) == "match" end
check(not sure({ title = "The Rift", authors = "Dan Brown" }, "Dan Simmons"), "same first name, different author: not a sure match")
check(not sure({ title = "The Rift", authors = "Ludwig van Beethoven" }, "Vincent van Gogh"), "shared particle: not a sure match")
check(sure({ title = "The Rift", authors = "Watts, Peter\nStephenson, Neal" }, "Neal Stephenson, Peter Watts"),
  "KOReader's \"Last, First\" lines agree with Audiobookshelf's names")
check(sure({ title = "The Rift", authors = "Le Guin, Ursula K." }, "Ursula K. Le Guin"), "surname with a particle")
check(sure({ title = "The Rift", authors = "Martin Luther King Jr." }, "Martin Luther King"), "Jr. skipped")
check(sure({ title = "The Rift", authors = "Neal Stephenson, Peter Watts" }, "Peter Watts"), "a list of names, any one agreeing")
check(sure({ filename = "The Rift - Watts.epub" }, "Peter Watts"), "filename: title first, surname after")
check(not sure({ title = "The Rift", authors = "Martin Luther King, Jr." }, "Kurt Vonnegut, Jr."), "a lone Jr. is not a surname")
check(not sure({ title = "The Rift", authors = "García Márquez, Gabriel" }, "Peter Gabriel")
  and sure({ title = "The Rift", authors = "García Márquez, Gabriel" }, "Gabriel García Márquez"),
  "\"Last, First\" with a two-word surname: the given name doesn't count")
check(not sure({ title = "The Rift", authors = "O'Brian, Patrick" }, "Danica Patrick")
  and sure({ title = "The Rift", authors = "O’Brian, Patrick" }, "Patrick O'Brian"), "O'Brian, curly apostrophe too")
check(sure({ title = "The Rift", authors = "Saint-Exupéry, Antoine de" }, "Antoine de Saint-Exupéry")
  and not sure({ title = "The Rift", authors = "Saint-Exupéry, Antoine de" }, "Ana de Armas"), "trailing particle")
check(sure({ title = "The Rift", authors = "Emily Wilson" }, "Homer, Emily Wilson"), "server's first author a single name")
check(sure({ filename = "The Rift - Tolkien J.R.R..epub" }, "J. R. R. Tolkien"), "initials after the surname")
check(sure({ title = "The Rift", authors = "Vonnegut, Kurt, Jr." }, "Kurt Vonnegut, Jr."), "Last, First, Jr.")
check(#res14.none == 1 and res14.none[1].info.filename == "random notes.pdf", "no candidate: listed as no match")
check(AL.resolve({ filename = "x.epub", size = 10 }, { { id = "r1", ebook_filename = "x.epub" },
  { id = "r2", ebook_filename = "y.epub", ebook_size = 10 } }) == nil,
  "two candidates both confirmed by the server's file: neither is linked")
check((AL.resolve({ filename = "x.epub", size = 10 }, { { id = "r1", ebook_filename = "x.epub" },
  { id = "r2", ebook_filename = "y.epub", ebook_size = 9 } }) or {}).id == "r1", "one confirmed: that one")
check(BookMapping:getMapping(p_anathem) == nil, "scanning alone links nothing")

-- the screens: folder chooser, summary, confirm list, review, search
local ALUI = require("audiobookshelf/autolinkui")
local ui14 = ALUI:new()
ui14:start(); H.choose_dir(lib)
local summary = last_shown()
check(summary.title:find("Found on Audiobookshelf: 4", 1, true) and summary.title:find("Possible matches to check: 2", 1, true)
  and summary.title:find("No match: 1", 1, true) and summary.title:find("Already linked: 1", 1, true), "summary: " .. summary.title)
check(summary.buttons[1][1].text == "Link 4 found…", "link button shows the count")
summary.buttons[1][1].callback()
local confirm14 = last_shown()
check(confirm14.title == "Link these 4 books?" and confirm14.text:find("Dune.epub\n    → Dune by Frank Herbert", 1, true),
  "confirm list shows file → book: " .. tostring(confirm14.text))
local listed = 0; for _ in confirm14.text:gmatch("→") do listed = listed + 1 end
check(listed == 4 and confirm14.buttons_table, "every match listed in a scrolling viewer, buttons kept apart from the text")
-- the X in the title bar goes back to the summary
confirm14.close_callback()
check(last_shown().title:find("Found on Audiobookshelf: 4", 1, true), "X goes back to the summary")
last_shown().buttons[1][1].callback()
confirm14 = last_shown()
check(BookMapping:getMapping(p_dune) == nil, "nothing linked before confirming")
-- check them one by one, to leave out a wrong one
check(confirm14.buttons_table[1][2].text == "Check one by one", "confirm offers checking one by one")
confirm14.buttons_table[1][2].callback()
local choice = last_shown()
check(choice.title:find("Dune.epub", 1, true) and choice.buttons[1][1].text == "Dune by Frank Herbert", "each match offered as a one-tap choice")
choice.buttons[1][1].callback()
check(BookMapping:getMapping(p_dune).library_item_id == "du1", "accepted one linked")
choice = last_shown()
check(choice.title:find("Anathem", 1, true), "next match")
choice.buttons[#choice.buttons][2].callback()   -- Skip: leave this one out
check(BookMapping:getMapping(p_anathem) == nil, "skipped match not linked")
-- tapping outside the dialog: nothing lost, back at the summary
choice = last_shown()
check(choice.title:find("blindsight.epub", 1, true), "next match")
choice.tap_close_callback()
summary = last_shown()
check(summary.title:find("Linked so far: 1", 1, true) and summary.buttons[1][1].text == "Check 4 possible matches",
  "dismissing a review keeps that book and the rest: " .. summary.title)

summary.buttons[1][1].callback()
for _, expect in ipairs{ "blindsight.epub", "The Name of the Wind", "Children of Time.epub" } do
  choice = last_shown()
  check(choice.title:find(expect, 1, true), "reviewing " .. expect .. ": " .. choice.title)
  choice.buttons[1][1].callback()
end
check(BookMapping:getMapping(p_wind).library_item_id == "nw" and BookMapping:getMapping(p_cot).library_item_id == "ct",
  "picked candidates linked")
choice = last_shown()
check(choice.title:find("mistborn.epub", 1, true) and choice.buttons[1][1].text == "Mistborn: The Well of Ascension by Brandon Sanderson",
  "the series lookalike is shown for you to decide")
choice.buttons[#choice.buttons][2].callback()   -- Skip
check(BookMapping:getMapping(p_mist) == nil, "lookalike skipped, not linked")
summary = last_shown()
check(summary.buttons[1][1].text == "Search for 1 without a match", "possible list done; no-match review offered")

summary.buttons[1][1].callback()
choice = last_shown()
check(choice.title:find("No match found", 1, true), "no-match book shown with search and skip")
-- Stop puts it back
choice.buttons[#choice.buttons][3].callback()
summary = last_shown()
check(summary.title:find("No match: 1", 1, true), "stop keeps the book for later")
summary.buttons[1][1].callback()
choice = last_shown()
choice.buttons[#choice.buttons][1].callback()   -- Search…
local search_input = last_shown()
check(search_input.input == "random notes", "search starts from the filename")
search_input.input = "dune herbert"
search_input.buttons[1][2].callback()
choice = last_shown()
check(choice.title:find('Results for "dune herbert"', 1, true) and #choice.buttons == 3
  and choice.buttons[1][1].text == "Dune by Frank Herbert" and choice.buttons[2][1].text == "Dune Messiah by Frank Herbert",
  "catalog search: every word in title or author")
choice.buttons[#choice.buttons][2].callback()     -- Skip
check(BookMapping:getMapping(p_notes) == nil, "skipped book not linked")
summary = last_shown()
check(summary.title:find("No match: 0", 1, true) and summary.buttons[1][1].text == "Close", "all reviewed")

-- a second scan offers only what is still unlinked
local res2 = AL.scan(lib)
check(res2.already == 5 and #res2.matched == 1 and #res2.possible == 1 and #res2.none == 1,
  "rescan: linked books not offered again, skipped ones are")

-- catalog unavailable
H.routes["GET /api/libraries/L1/items"] = { 500, nil, "err" }
ALUI:new():scan(lib)
check(last_shown().text:find("Could not fetch the Audiobookshelf catalog", 1, true), "catalog failure reported")

-- 15. Updating metadata from Audiobookshelf -----------------------------------------
local MS = require("audiobookshelf/metadatasync")
local mdir = settings_dir .. "/meta"
os.execute("mkdir -p '" .. mdir .. "'")
local function book(name) local path = mdir .. "/" .. name; local fh = io.open(path, "wb"); fh:write(string.rep(name, 100)); fh:close(); return path end
local function custom_of(path) local fp = H.sdr(path) .. "/custom_metadata.lua"; local fh = io.open(fp); if not fh then return nil end fh:close(); return dofile(fp) end
local m1 = book("m1.epub"); H.file_props[m1] = { title = "old title", authors = "A One", pages = 300 }
local m2 = book("m2.epub"); H.file_props[m2] = { title = "Two" }
local m5 = book("m5.epub"); H.file_props[m5] = { title = "Same", authors = "Ann Author" }
BookMapping:setMapping(m1, "m1", nil, "M1"); BookMapping:setMapping(m2, "m2", nil, "M2"); BookMapping:setMapping(m5, "m5", nil, "M5")
local function expanded(id, md, extra)
  local media = { metadata = md, tags = extra and extra.tags, coverPath = extra and extra.cover }
  return { 200, { id = id, media = media } }
end
H.routes["GET /api/items/m1"] = expanded("m1", { title = "Real Title", authors = { { name = "A One" }, { name = "B Two" } },
  series = { { name = "Saga", sequence = "3" } }, language = "en", genres = { "Fantasy" }, description = "Desc" },
  { tags = { "fav" }, cover = "/covers/m1.jpg" })
H.routes["GET /api/items/m2"] = expanded("m2", { title = "Two, from server", seriesName = "Other Saga #1.5" }, { cover = "/c" })
H.routes["GET /api/items/m5"] = expanded("m5", { title = "Same", authorName = "Ann Author" })

check(MS.propsFromItem({ media = { metadata = { seriesName = "Alpha #2, Beta #7", authorName = "X, Y" } } }).series == "Alpha"
  and MS.propsFromItem({ media = { metadata = { seriesName = "Alpha #2, Beta #7" } } }).series_index == 2
  and MS.propsFromItem({ media = { metadata = { authorName = "X, Y" } } }).authors == "X\nY",
  "series and authors from the minified fields too")

local plan1 = MS.planBook(m1, BookMapping:getMapping(m1))
local changed = {}; for k in pairs(plan1.changes) do changed[#changed+1] = k end; table.sort(changed)
check(table.concat(changed, ",") == "authors,description,keywords,language,series,series_index,title",
  "all differing fields planned: " .. table.concat(changed, ","))
check(plan1.changes.authors.to == "A One\nB Two" and plan1.changes.keywords.to == "Fantasy\nfav"
  and plan1.changes.series_index.to == 3 and plan1.changes.title.from == "old title", "values mapped for KOReader")
check(custom_of(m1) == nil and not H.opened_docs[m1], "planning writes nothing and opens no book")
check(MS.hasChanges(MS.planBook(m5, BookMapping:getMapping(m5))) == false, "same as the book's own metadata: nothing to do")
check(MS.planBook(mdir .. "/gone.epub", { library_item_id = "m1" }) == nil, "missing file skipped")

local open_ui = { document = { file = m1 }, doc_props = { title = "old title" },
  doc_settings = { getCustomMetadataFile = function(_, reset) H.reset_meta_cache = reset end } }
check(MS.applyBook(plan1, open_ui), "metadata written")
local c1 = custom_of(m1)
check(c1 and c1.custom_props.title == "Real Title" and c1.custom_props.series == "Saga" and c1.doc_props.title == "old title"
  and c1.doc_props.pages == 300, "custom metadata as KOReader stores it, with a copy of the original")
check(H.opened_docs[m1], "original metadata read from the book when first customizing it")
check(open_ui.doc_props.title == "Real Title" and open_ui.doc_props.display_title == "Real Title" and H.reset_meta_cache,
  "the open book shows the new metadata at once")
check(BookMapping:getMapping(m1).metadata_applied.title == "Real Title", "the plugin remembers what it wrote")
check(not MS.hasChanges(MS.planBook(m1, BookMapping:getMapping(m1))), "second run: nothing to do")

-- you edit the title yourself; the server changes title, series and drops the language
c1.custom_props.title = "My Own Title"
local fh = io.open(H.sdr(m1) .. "/custom_metadata.lua", "w"); fh:write("return " .. H.serialize(c1) .. "\n"); fh:close()
H.routes["GET /api/items/m1"] = expanded("m1", { title = "Newer Title", authors = { { name = "A One" }, { name = "B Two" } },
  series = { { name = "Saga Two", sequence = "3" } }, genres = { "Fantasy" }, description = "Desc" },
  { tags = { "fav" }, cover = "/covers/m1.jpg" })
local plan1b = MS.planBook(m1, BookMapping:getMapping(m1))
check(plan1b.changes.title == nil and plan1b.kept[1] == "title", "your own edit is kept")
check(plan1b.changes.series.to == "Saga Two", "the plugin's own earlier value is updated")
check(plan1b.changes.language and plan1b.changes.language.to == nil, "a value removed on the server is reset to the book's own")
MS.applyBook(plan1b)
c1 = custom_of(m1)
check(c1.custom_props.title == "My Own Title" and c1.custom_props.series == "Saga Two" and c1.custom_props.language == nil,
  "written: edit kept, series updated, language reset")

-- covers: the server's cover is set; your own cover is kept
H.routes["GET /api/items/m1/cover"] = { 200, nil, "JPEGDATA" }
check(MS.applyCover(plan1b, settings_dir) == "updated" and slurp(H.sdr(m1) .. "/cover.jpg") == "JPEGDATA", "cover set")
check(BookMapping:getMapping(m1).cover_applied, "plugin remembers it set the cover")
H.routes["GET /api/items/m1/cover"] = { 200, nil, "NEWJPEG" }
check(MS.applyCover(plan1b, settings_dir) == "updated" and slurp(H.sdr(m1) .. "/cover.jpg") == "NEWJPEG", "its own cover is replaced")
os.execute("mkdir -p '" .. H.sdr(m2) .. "'")
fh = io.open(H.sdr(m2) .. "/cover.png", "wb"); fh:write("MINE"); fh:close()
local plan2 = MS.planBook(m2, BookMapping:getMapping(m2))
check(MS.applyCover(plan2, settings_dir) == "kept" and slurp(H.sdr(m2) .. "/cover.png") == "MINE", "your own cover is kept")
check(MS.applyCover(MS.planBook(m5, BookMapping:getMapping(m5)), settings_dir) == "no_cover", "no cover on the server: not a failure")
H.routes["GET /api/items/m5"] = expanded("m5", { title = "Same", authorName = "Ann Author" }, { cover = "/c5" })
H.routes["GET /api/items/m5/cover"] = { 404, nil, "none" }
check(MS.applyCover(MS.planBook(m5, BookMapping:getMapping(m5)), settings_dir) == "failed", "cover download failure reported")
H.routes["GET /api/items/m5"] = expanded("m5", { title = "Same", authorName = "Ann Author" })
-- you remove the plugin's cover in Book information, then set your own: both are respected
os.remove(H.sdr(m1) .. "/cover.jpg")
check(MS.applyCover(plan1b, settings_dir) == "kept" and slurp(H.sdr(m1) .. "/cover.jpg") == nil, "a removed plugin cover stays removed")
fh = io.open(H.sdr(m1) .. "/cover.png", "wb"); fh:write("MY OWN COVER"); fh:close()
check(MS.applyCover(plan1b, settings_dir) == "kept" and slurp(H.sdr(m1) .. "/cover.png") == "MY OWN COVER",
  "your cover set after removing the plugin's is kept")
os.remove(H.sdr(m1) .. "/cover.png")
check(slurp(settings_dir .. "/abs_cover_m1.jpg") == nil and slurp(settings_dir .. "/abs_cover_m5.jpg") == nil, "temporary cover files removed")

-- you reset a field the plugin wrote: it stays reset until the server changes it
c1 = custom_of(m1); c1.custom_props.series = nil
fh = io.open(H.sdr(m1) .. "/custom_metadata.lua", "w"); fh:write("return " .. H.serialize(c1) .. "\n"); fh:close()
local plan1c = MS.planBook(m1, BookMapping:getMapping(m1))
check(plan1c.changes.series == nil, "a reset field is not written again")
H.routes["GET /api/items/m1"] = expanded("m1", { title = "Newer Title", authors = { { name = "A One" }, { name = "B Two" } },
  series = { { name = "Saga Three", sequence = "3" } }, genres = { "Fantasy" }, description = "Desc" }, { tags = { "fav" }, cover = "/covers/m1.jpg" })
plan1c = MS.planBook(m1, BookMapping:getMapping(m1))
check(plan1c.changes.series and plan1c.changes.series.to == "Saga Three", "until Audiobookshelf has a new value")
H.routes["GET /api/items/m1"] = expanded("m1", { title = "Newer Title", authors = { { name = "A One" }, { name = "B Two" } },
  series = { { name = "Saga Two", sequence = "3" } }, genres = { "Fantasy" }, description = "Desc" }, { tags = { "fav" }, cover = "/covers/m1.jpg" })

-- language: KOReader needs a tag (it picks hyphenation from it)
check(MS.languageTag("English") == "en" and MS.languageTag("fr") == "fr" and MS.languageTag("pt-BR") == "pt-BR"
  and MS.languageTag("Klingon (tlhIngan Hol)") == nil, "language names become tags; unknown text is not written")
check(MS.languageTag("Old") == nil and MS.languageTag("N/A") == nil and MS.languageTag("No") == nil
  and MS.languageTag("May") == nil and MS.languageTag("xx-YY") == nil, "only known codes pass as tags")
check(MS.languageTag("eng") == "en" and MS.languageTag("ger") == "de" and MS.languageTag("nob") == "no"
  and MS.languageTag("zh_Hant") == "zh-Hant" and MS.languageTag("pt-BR") == "pt-BR",
  "codes written as KOReader's hyphenation finds them")
check(MS.languageTag("hy") == "hy" and MS.languageTag("ka") == "ka" and MS.languageTag("ta") == "ta"
  and MS.languageTag("zul") == "zu" and MS.languageTag("fur") == "fur" and MS.languageTag("Georgian") == "ka"
  and MS.languageTag("kat") == "ka" and MS.languageTag("geo") == "ka" and MS.languageTag("pnb") == "pa",
  "every language KOReader has rules for is kept")
check(MS.languageTag("FRANÇAIS") == "fr" and MS.languageTag("ESPAÑOL") == "es", "names in capitals with accents")
local m6 = book("m6.epub"); H.file_props[m6] = { title = "Six", language = "fr" }
BookMapping:setMapping(m6, "m6", nil, "M6")
H.routes["GET /api/items/m6"] = expanded("m6", { title = "Six", language = "French" })
check(not MS.hasChanges(MS.planBook(m6, BookMapping:getMapping(m6))), "'French' on the server, 'fr' in the book: left alone")
H.file_props[m6] = { title = "Six", language = "en-US" }
H.routes["GET /api/items/m6"] = expanded("m6", { title = "Six", language = "English" })
check(not MS.hasChanges(MS.planBook(m6, BookMapping:getMapping(m6))), "'en-US' kept for 'English'")
H.routes["GET /api/items/m6"] = expanded("m6", { title = "Six", language = "Elvish" })
check(not MS.hasChanges(MS.planBook(m6, BookMapping:getMapping(m6))), "unrecognised language not written")
H.file_props[m6] = { title = "Six" }
H.routes["GET /api/items/m6"] = expanded("m6", { title = "Six", language = "German" })
local p6 = MS.planBook(m6, BookMapping:getMapping(m6))
check(p6.changes.language and p6.changes.language.to == "de", "a missing language is written as a tag")

-- title reset with no title in the book: the file name is shown, as in KOReader
local m7 = book("m7.epub"); H.file_props[m7] = {}
BookMapping:setMapping(m7, "m7", nil, "M7")
H.routes["GET /api/items/m7"] = expanded("m7", { title = "Seven" })
local ui7 = { document = { file = m7 }, doc_props = {}, doc_settings = { getCustomMetadataFile = function() end } }
MS.applyBook(MS.planBook(m7, BookMapping:getMapping(m7)), ui7)
check(ui7.doc_props.display_title == "Seven", "title applied")
H.routes["GET /api/items/m7"] = expanded("m7", {})
MS.applyBook(MS.planBook(m7, BookMapping:getMapping(m7)), ui7)
check(ui7.doc_props.title == nil and ui7.doc_props.display_title == "m7", "title reset: file name shown")

-- a book KOReader never opened: its own values are unknown while planning,
-- so the plan may list a server value the book already has; applying finds
-- that out and writes no override for it, and the next run has nothing to do
local m8 = book("m8.epub"); H.file_props[m8] = { title = "Eight", authors = "Real Author", language = "en-GB" }
H.unopened = { [m8] = true }
BookMapping:setMapping(m8, "m8", nil, "M8")
H.routes["GET /api/items/m8"] = expanded("m8", { title = "Eight, revised", authorName = "Real Author", language = "English" })
local p8 = MS.planBook(m8, BookMapping:getMapping(m8))
check(p8.changes.authors and p8.changes.title, "never-opened book: planned against unknown own values")
MS.applyBook(p8)
H.unopened = nil
local c8 = custom_of(m8).custom_props
check(c8.title == "Eight, revised" and c8.authors == nil and c8.language == nil,
  "values the book already has are not written as overrides")
check(not MS.hasChanges(MS.planBook(m8, BookMapping:getMapping(m8))), "and the next run has nothing to do")

-- a never-opened book whose metadata already matches the server: found out
-- once, remembered, and not planned again on every run
local m10 = book("m10.epub"); H.file_props[m10] = { title = "Ten", authors = "Ten Author", language = "en" }
H.unopened = { [m10] = true }
BookMapping:setMapping(m10, "m10", nil, "M10")
H.routes["GET /api/items/m10"] = expanded("m10", { title = "Ten", authorName = "Ten Author", language = "eng" })
local p10 = MS.planBook(m10, BookMapping:getMapping(m10))
check(MS.hasChanges(p10), "first plan: the book's own values are unknown")
local ok10, outcome10 = MS.applyBook(p10)
check(ok10 and outcome10 == "unchanged" and custom_of(m10) == nil, "nothing to write: reported as unchanged, no file")
check(not MS.hasChanges(MS.planBook(m10, BookMapping:getMapping(m10))), "next plan uses the remembered values: nothing to do")
H.unopened = nil

-- resetting: when nothing custom is left, the custom metadata file goes away
H.routes["GET /api/items/m2"] = expanded("m2", { title = "Two, from server" })
MS.applyBook(MS.planBook(m2, BookMapping:getMapping(m2)))
check(custom_of(m2).custom_props.title == "Two, from server", "m2 customized")
H.routes["GET /api/items/m2"] = expanded("m2", { title = "Two" })
local plan2b = MS.planBook(m2, BookMapping:getMapping(m2))
check(plan2b.changes.title and plan2b.changes.title.to == nil, "server now matches the book: the override is dropped")
MS.applyBook(plan2b)
check(custom_of(m2) == nil, "no custom fields left: custom metadata file removed")

-- the screens
H.routes["GET /api/items/m2"] = expanded("m2", { title = "Two, again from server" })
H.events = {}
local before_online = H.ran_when_online or 0
local msui = require("audiobookshelf/metadatasyncui"):new{}
msui:start()
check((H.ran_when_online or 0) == before_online + 1, "turns Wi-Fi on first")
local sm = last_shown()
-- (books linked in earlier sections are checked too)
local planned = {}; for _, pl in ipairs(msui.result.plans) do planned[pl.path] = true end
local np = #msui.result.plans
check(planned[m2] and not planned[m1] and not planned[m5], "m2 has changes; m1 (only your edit differs) and m5 don't")
check(msui.result.kept == 2 and sm.title:find("Books with new metadata: " .. np, 1, true) and sm.title:find("Fields you edited yourself, kept: 2", 1, true)
  and sm.title:find("no longer on the device", 1, true), "summary: " .. sm.title)
check(sm.buttons[1][1].text == "Show changes" and sm.buttons[2][1].text == "Update " .. np .. " books"
  and sm.buttons[3][1].text == "Update " .. np .. " books and all covers", "summary buttons")
-- keep only m2's plan, so the rest of this section is about it
for i = #msui.result.plans, 1, -1 do if msui.result.plans[i].path ~= m2 then table.remove(msui.result.plans, i) end end
sm.buttons[1][1].callback()
local ch = last_shown()
check(ch.text:find("m2.epub", 1, true) and ch.text:find("title → Two, again from server", 1, true), "changes listed: " .. tostring(ch.text))
check(custom_of(m2) == nil, "showing changes writes nothing")
ch.buttons_table[1][1].callback()
last_shown().buttons[2][1].callback()
check(custom_of(m2).custom_props.title == "Two, again from server" and msui.summary.updated == 1, "update writes the changes")
local inval = 0; for _, ev in ipairs(H.events) do if ev.name == "InvalidateMetadataCache" and ev.arg == m2 then inval = inval + 1 end end
check(inval == 1 and H.events[#H.events].name == "BookMetadataChanged", "file browser told to refresh")
check(last_shown().text:find("Updated metadata for 1 books.", 1, true), "result shown: " .. last_shown().text)

-- 16. Jump to the audiobook position -------------------------------------------
;(function()
  local AP = require("audiobookshelf/audiobookposition")
  local toc = {
    { title = "Copyright", page = 2, depth = 1 },
    { title = "Book Nine Summary", page = 4, depth = 1 },
    { title = "1. Aftermath", page = 10, depth = 1 },
    { title = "2. Harder Than They’ve Been", page = 30, depth = 1 },
    { title = "Part of two", page = 40, depth = 2 },
    { title = "3. Developing Any Skill", page = 50, depth = 1 },
    { title = "Appendix I: Abilities", page = 80, depth = 1 },
  }
  check(AP.matchChapter("Chapter 2", toc) == 4 and AP.matchChapter("Ch. 3", toc) == 6 and AP.matchChapter("Chapter 01", toc) == 3,
    "chapter number matches \"2. Title\"")
  check(AP.matchChapter("Aftermath", toc) == 3 and AP.matchChapter("1. Aftermath", toc) == 3
    and AP.matchChapter("Chapter 1: Aftermath", toc) == 3, "title with or without its number")
  check(AP.matchChapter("Harder Than They've Been", toc) == 4, "curly and straight apostrophes agree")
  check(AP.matchChapter("Opening Credits", toc) == nil, "no match: nil")
  check(AP.matchChapter("Chapter 2", { { title = "2. A" }, { title = "Chapter 2" } }) == 2,
    "the same title wins over a shared number")
  check(AP.matchChapter("Chapter 7", { { title = "7. A" }, { title = "Seven: 7 B" }, { title = "7 C" } }) == 1,
    "only titles written as a chapter number count as one")
  check(AP.matchChapter("Chapter 7", { { title = "7. A" }, { title = "Chapter 7: B" } }) == nil,
    "two entries with the number: neither")
  check(AP.matchChapter("Chapter 10", { { title = "Prologue" }, { title = "10 Years Later" }, { title = "1984" } }) == nil,
    "a title that starts with a number is not that chapter")
  check(AP.matchChapter("Глава 1", { { title = "Часть 1" }, { title = "Глава 1" } }) == 2,
    "letters outside ASCII are kept: chapter 1 is not part 1")

  local chapters = { { title = "Opening Credits", start = 0, ["end"] = 30 }, { title = "Chapter 1", start = 30, ["end"] = 1030 },
    { title = "Chapter 2", start = 1030, ["end"] = 2030 }, { title = "Empty", start = 2030, ["end"] = 2030 },
    { title = "Chapter 3", start = 2030, ["end"] = 2100 } }
  local dur = 3600
  local t = AP.target(AP.listening({ currentTime = 1530 }, dur), chapters, toc, 100)
  check(t and t.page == 40 and t.ebook_chapter == "2. Harder Than They’ve Been" and not t.estimated and not t.doubtful,
    "halfway through audio chapter 2: halfway through the ebook's chapter 2, subsections included: " .. tostring(t and t.page))
  t = AP.target(AP.listening({ currentTime = 10 }, dur), chapters, toc, 100)
  check(t and t.estimated and t.audio_chapter == "Opening Credits" and t.page == 1, "no matching chapter: estimated from the percentage")
  t = AP.target(AP.listening({ currentTime = 1029.9 }, dur), chapters, toc, 100)
  check(t.page == 29, "end of a chapter stays inside it: " .. t.page)
  t = AP.target(AP.listening({ currentTime = 2065 }, dur), chapters, toc, 100)
  check(t.ebook_chapter == "3. Developing Any Skill" and t.page == 65, "a zero-length chapter is skipped: " .. t.page)
  local last_toc = { { title = "1. A", page = 1 }, { title = "2. B", page = 51 } }
  t = AP.target(AP.listening({ currentTime = 1999 }, 2000), { { title = "Chapter 1", start = 0, ["end"] = 1000 },
    { title = "Chapter 2", start = 1000, ["end"] = 2000 } }, last_toc, 100)
  check(t.page == 100, "the last chapter runs to the end of the book: " .. t.page)
  t = AP.target(AP.listening({ currentTime = 5000 }, 2000), { { title = "Chapter 1", start = 0, ["end"] = 1000 },
    { title = "Chapter 2", start = 1000, ["end"] = 2000 } }, last_toc, 100)
  check(t.ebook_chapter == "2. B" and t.page == 100, "past the last chapter's end: the end of the last chapter")
  t = AP.target(AP.listening({ currentTime = 2000 }, 2000), { { title = "Chapter 1", start = 0, ["end"] = 1000 },
    { title = "Chapter 2", start = 1000, ["end"] = 2000 }, { title = "End", start = 2000, ["end"] = 2000 } }, last_toc, 100)
  check(t.ebook_chapter == "2. B", "a zero-length chapter at the end doesn't count as the last one")
  t = AP.target(AP.listening({ currentTime = 1030 }, dur), chapters, toc, 100)
  check(t.ebook_chapter == "2. Harder Than They’ve Been" and t.page == 30, "a chapter's end time is the next one's start")
  t = AP.target(AP.listening({ currentTime = 900 }, 1000), { { title = "Chapter 1", start = 0, ["end"] = 1000 } },
    { { title = "1. A", page = 10 }, { title = "2. B", page = 10 }, { title = "3. C", page = 20 } }, 100)
  check(t.page == 10, "the next chapter on the same page ends this one there: " .. t.page)
  -- audio tracks named "01", "02": matched by number, but far from the percentage
  t = AP.target(AP.listening({ currentTime = 3000 }, 7200), { { title = "01", start = 0, ["end"] = 3600 },
    { title = "02", start = 3600, ["end"] = 7200 } }, { { title = "1. A", page = 1 }, { title = "2. B", page = 11 },
    { title = "3. C", page = 21 } }, 100)
  check(t.doubtful and t.page == 9 and t.estimate_page == 42, "a matched chapter far from the percentage is doubtful")
  check(AP.promptText(t, 5):find("far from where", 1, true), "and the prompt warns about it")
  check(AP.listening({ ebookProgress = 0.5, progress = 0, currentTime = 0 }, dur) == nil, "no listening: nothing to jump to")
  check(AP.listening({ isFinished = true, progress = 1, currentTime = 0 }, 0) == nil, "no audiobook (duration 0): nothing")
  check(AP.listening({ progress = 0.5 }, 2000).time == 1000, "no time: from the record's progress")
  check(AP.listening({ currentTime = 500, progress = 1 }, 2000).fraction == 0.25, "the time wins over the record's progress")

  -- the prompt, then the jump
  local jumps = {}
  local cur = 12
  local book_ui = { document = { file = "/x/hwfwm10.epub", getPageCount = function() return 100 end },
    getCurrentPage = function() return cur end,
    toc = { fillToc = function(self) self.toc = toc end },
    handleEvent = function(_, ev) jumps[#jumps + 1] = ev end }
  H.routes["GET /api/me/progress/ap1"] = { 200, { ebookProgress = 0.12, progress = 0.73, currentTime = 1530 } }
  H.routes["GET /api/items/ap1"] = { 200, { id = "ap1", media = { duration = dur, chapters = chapters } } }
  AP.offer(book_ui, { library_item_id = "ap1" })
  local box = last_shown()
  check(box.ok_text == "Jump" and box.text:find("Chapter 2, 8:20 in", 1, true) and box.text:find("page 12 to page 40", 1, true),
    "asks first, naming both chapters and pages: " .. tostring(box.text))
  check(#jumps == 0, "nothing moves before confirming")
  box:press("ok")
  check(jumps[1] and jumps[1].name == "GotoPage" and jumps[1].arg == 40, "Jump goes to the page")
  cur = 40
  AP.offer(book_ui, { library_item_id = "ap1" })
  check(last_shown().text == "Already at the audiobook position (page 40).", "already there: says so, no prompt")
  cur = 12
  H.routes["GET /api/items/ap1"] = { 200, { id = "ap1", media = { duration = dur, chapters = {} } } }
  AP.offer(book_ui, { library_item_id = "ap1" })
  check(last_shown().text:find("no chapter at this point", 1, true) and last_shown().text:find("about page 43", 1, true),
    "no chapters: the percentage, said to be an estimate")
  last_shown():onClose()
  check(#jumps == 1, "cancel doesn't move")
  H.routes["GET /api/items/ap1"] = { 500, nil, "err" }
  AP.offer(book_ui, { library_item_id = "ap1" })
  check(last_shown().text == "Could not fetch the audiobook from the server.", "item can't be fetched: says so")
  H.routes["GET /api/items/ap1"] = { 404, nil, "Not Found" }
  H.last_timeout = nil
  AP.offer(book_ui, { library_item_id = "ap1" })
  check(last_shown().text:find("no longer on the server", 1, true), "item deleted: says so")
  check(H.last_timeout and H.last_timeout[1] == 5, "the item is fetched with short timeouts, not the defaults")
  H.routes["GET /api/items/ap1"] = { 200, { id = "ap1", media = { duration = 0, chapters = {} } } }
  H.routes["GET /api/me/progress/ap1"] = { 200, { ebookProgress = 1, progress = 1, isFinished = true, currentTime = 0 } }
  AP.offer(book_ui, { library_item_id = "ap1" })
  check(last_shown().text == "This book has no audiobook on the server.", "ebook only: no jump to its end")
  H.routes["GET /api/items/ap1"] = { 200, { id = "ap1", media = { duration = dur, chapters = chapters } } }
  H.routes["GET /api/me/progress/ap1"] = { 404, nil, "Not Found" }
  AP.offer(book_ui, { library_item_id = "ap1" })
  check(last_shown().text == "No audiobook listening position on the server for this book.", "nothing listened: says so")
  check(#jumps == 1, "no jump without confirming")
end)()

print(("all %d checks passed"):format(pass))
