-- Screens for linking books in a folder (see autolink.lua for the matching).
-- The summary is the hub: link what was found (after seeing the list),
-- review possible matches, review books without a match, or close.
local AutoLink = require("audiobookshelf/autolink")
local ButtonDialog = require("ui/widget/buttondialog")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local NetworkMgr = require("ui/network/manager")
local Settings = require("audiobookshelf/settings")
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local T = require("ffi/util").template

local AutoLinkUI = {
    -- rows of candidates or search results offered for one book
    MAX_CHOICES = 8,
}

local function entryText(entry)
    if entry.author and entry.author ~= "" then
        return T(_("%1 by %2"), entry.title, entry.author)
    end
    return entry.title
end

local function repaint()
    if UIManager.forceRePaint then UIManager:forceRePaint() end
end

function AutoLinkUI:new(o)
    o = o or {}
    setmetatable(o, self)
    self.__index = self
    return o
end

-- Step 1: pick a folder, then scan it.
function AutoLinkUI:start()
    local start_dir = Settings:read("download_dir")
    if not start_dir and G_reader_settings then
        start_dir = G_reader_settings:readSetting("home_dir") or G_reader_settings:readSetting("lastdir")
    end
    require("ui/downloadmgr"):new{
        onConfirm = function(path)
            NetworkMgr:runWhenConnected(function()
                self:scan(path)
            end)
        end,
    }:chooseDir(start_dir)
end

function AutoLinkUI:scan(dir)
    self.dir = dir
    local msg = InfoMessage:new{ text = _("Fetching the Audiobookshelf catalog…") }
    UIManager:show(msg)
    repaint()
    local shown = msg
    local result, err = AutoLink.scan(dir, function(i, n)
        if i == 1 or i % 25 == 0 then
            UIManager:close(shown)
            shown = InfoMessage:new{ text = T(_("Matching books: %1 of %2"), i, n) }
            UIManager:show(shown)
            repaint()
        end
    end)
    UIManager:close(shown)
    if not result then
        UIManager:show(InfoMessage:new{
            text = err == "catalog" and _("Could not fetch the Audiobookshelf catalog. Check network and settings.")
                or _("Scan failed."),
        })
        return
    end
    self.result = result
    self.linked = 0
    self.skipped = 0
    self:showSummary()
end

-- Step 2: the hub.
function AutoLinkUI:showSummary()
    local r = self.result
    local lines = {
        T(_("Folder: %1"), self.dir),
        "",
        T(_("Found on Audiobookshelf: %1"), #r.matched),
        T(_("Possible matches to check: %1"), #r.possible),
        T(_("No match: %1"), #r.none),
        T(_("Already linked: %1"), r.already),
    }
    if self.linked > 0 then
        table.insert(lines, "")
        table.insert(lines, T(_("Linked so far: %1"), self.linked))
    end
    local dialog
    local function choose(fn)
        return function()
            UIManager:close(dialog)
            fn()
        end
    end
    local buttons = {}
    if #r.matched > 0 then
        table.insert(buttons, {{
            text = T(_("Link %1 found…"), #r.matched),
            callback = choose(function() self:confirmMatched() end),
        }})
    end
    if #r.possible > 0 then
        table.insert(buttons, {{
            text = T(_("Check %1 possible matches"), #r.possible),
            callback = choose(function() self:review("possible") end),
        }})
    end
    if #r.none > 0 then
        table.insert(buttons, {{
            text = T(_("Search for %1 without a match"), #r.none),
            callback = choose(function() self:review("none") end),
        }})
    end
    table.insert(buttons, {{
        text = _("Close"),
        callback = choose(function() end),
    }})
    dialog = ButtonDialog:new{
        title = table.concat(lines, "\n"),
        buttons = buttons,
    }
    self.dialog = dialog
    UIManager:show(dialog)
end

-- Step 3a: show what will be linked, then link it. The list scrolls (a
-- dialog title doesn't, and a long list would push the buttons off screen).
function AutoLinkUI:confirmMatched()
    local r = self.result
    local lines = {}
    for __, m in ipairs(r.matched) do
        table.insert(lines, T(_("%1\n    → %2"), m.info.filename, entryText(m.entry)))
    end
    local dialog
    local closing_by_button = false
    dialog = TextViewer:new{
        title = T(_("Link these %1 books?"), #r.matched),
        text = table.concat(lines, "\n\n"),
        show_menu = false,
        -- the X in the title bar goes back, like the Back button
        close_callback = function()
            if not closing_by_button then self:showSummary() end
        end,
        buttons_table = {{
            {
                text = _("Back"),
                callback = function()
                    closing_by_button = true
                    UIManager:close(dialog)
                    self:showSummary()
                end,
            },
            {
                -- to leave out a wrong one: go through them, one tap each
                text = _("Check one by one"),
                callback = function()
                    closing_by_button = true
                    UIManager:close(dialog)
                    for i = #r.matched, 1, -1 do
                        local m = r.matched[i]
                        table.insert(r.possible, 1, { info = m.info, candidates = { m.entry } })
                    end
                    r.matched = {}
                    self:review("possible")
                end,
            },
            {
                text = T(_("Link %1"), #r.matched),
                callback = function()
                    closing_by_button = true
                    UIManager:close(dialog)
                    for __, m in ipairs(r.matched) do
                        AutoLink.link(m.info, m.entry)
                    end
                    self.linked = self.linked + #r.matched
                    r.matched = {}
                    self:showSummary()
                end,
            },
        }},
    }
    self.dialog = dialog
    UIManager:show(dialog)
end

-- Step 3b: one book at a time, from the "possible" or "none" list.
function AutoLinkUI:review(which)
    local list = self.result[which]
    local current = table.remove(list, 1)
    if not current then
        self:showSummary()
        return
    end
    self:showChoices(which, current, current.candidates or {})
end

function AutoLinkUI:showChoices(which, current, choices, heading)
    local list = self.result[which]
    local info = current.info
    local dialog
    local function choose(fn)
        return function()
            UIManager:close(dialog)
            fn()
        end
    end
    local buttons = {}
    for i, entry in ipairs(choices) do
        if i > self.MAX_CHOICES then break end
        table.insert(buttons, {{
            text = entryText(entry),
            callback = choose(function()
                AutoLink.link(info, entry)
                self.linked = self.linked + 1
                self:review(which)
            end),
        }})
    end
    table.insert(buttons, {
        {
            text = _("Search…"),
            callback = choose(function() self:searchFor(which, current) end),
        },
        {
            text = _("Skip"),
            callback = choose(function()
                self.skipped = self.skipped + 1
                self:review(which)
            end),
        },
        {
            text = _("Stop"),
            callback = choose(function()
                -- put it back so it can be reviewed later
                table.insert(list, 1, current)
                self:showSummary()
            end),
        },
    })
    local known = info.title and T(_("\nKOReader: %1"), info.title .. (info.authors and (" – " .. info.authors:gsub("\n", ", ")) or "")) or ""
    local title = T(_("%1 left\n\n%2%3"), #list + 1, info.filename, known)
    if heading then
        title = title .. "\n\n" .. heading
    elseif #choices == 0 then
        title = title .. "\n\n" .. _("No match found. Search, or skip.")
    else
        title = title .. "\n\n" .. _("Which Audiobookshelf book is this?")
    end
    dialog = ButtonDialog:new{
        title = title,
        buttons = buttons,
        -- tapping outside or Back: like Stop, nothing is lost
        tap_close_callback = function()
            table.insert(list, 1, current)
            self:showSummary()
        end,
    }
    self.dialog = dialog
    UIManager:show(dialog)
end

function AutoLinkUI:searchFor(which, current)
    local info = current.info
    local guess = info.title or info.filename:gsub("%.[^.]+$", ""):gsub("_", " ")
    local input
    input = InputDialog:new{
        title = _("Search the Audiobookshelf catalog"),
        input = guess,
        buttons = {{
            {
                text = _("Cancel"),
                id = "close",
                callback = function()
                    UIManager:close(input)
                    self:showChoices(which, current, current.candidates or {})
                end,
            },
            {
                text = _("Search"),
                is_enter_default = true,
                callback = function()
                    local query = input:getInputText()
                    UIManager:close(input)
                    local results = AutoLink.search(self.result.catalog, query, self.MAX_CHOICES)
                    local heading = #results == 0 and T(_("Nothing found for \"%1\"."), query)
                        or T(_("Results for \"%1\":"), query)
                    self:showChoices(which, current, results, heading)
                end,
            },
        }},
    }
    self.input = input
    UIManager:show(input)
    if input.onShowKeyboard then input:onShowKeyboard() end
end

return AutoLinkUI
