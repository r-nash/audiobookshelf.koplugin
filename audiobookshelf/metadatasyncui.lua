-- Screens for updating linked books' metadata (see metadatasync.lua).
-- Checks every linked book, shows what would change, and writes only after
-- you choose Update.
local ButtonDialog = require("ui/widget/buttondialog")
local DataStorage = require("datastorage")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local MetadataSync = require("audiobookshelf/metadatasync")
local NetworkMgr = require("ui/network/manager")
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local T = require("ffi/util").template

local MetadataSyncUI = {}

local FIELD_NAMES = {
    title = _("title"), authors = _("authors"), series = _("series"), series_index = _("series number"),
    language = _("language"), keywords = _("keywords"), description = _("description"),
}

local function repaint()
    if UIManager.forceRePaint then UIManager:forceRePaint() end
end

function MetadataSyncUI:new(o)
    o = o or {}
    setmetatable(o, self)
    self.__index = self
    return o
end

-- ui: the ReaderUI or FileManager, so an open book updates at once
function MetadataSyncUI:start()
    NetworkMgr:runWhenConnected(function()
        self:check()
    end)
end

function MetadataSyncUI:check()
    local shown = InfoMessage:new{ text = _("Checking linked books…") }
    UIManager:show(shown)
    repaint()
    local result = MetadataSync.planAll(function(i, n)
        if i % 10 == 0 then
            UIManager:close(shown)
            shown = InfoMessage:new{ text = T(_("Checking linked books: %1 of %2"), i, n) }
            UIManager:show(shown)
            repaint()
        end
    end)
    UIManager:close(shown)
    self.result = result
    self:showSummary()
end

function MetadataSyncUI:showSummary()
    local r = self.result
    if #r.all == 0 and r.missing == 0 and r.failed == 0 then
        UIManager:show(InfoMessage:new{
            text = _("No linked books. Download books through the plugin, or use \"Link books in a folder…\", to link them."),
        })
        return
    end
    local lines = {
        T(_("Books with new metadata: %1"), #r.plans),
        T(_("Already up to date: %1"), r.unchanged),
    }
    if r.kept > 0 then
        table.insert(lines, T(_("Fields you edited yourself, kept: %1"), r.kept))
    end
    if r.missing > 0 then
        table.insert(lines, T(_("Linked files no longer on the device: %1"), r.missing))
    end
    if r.failed > 0 then
        table.insert(lines, T(_("Could not fetch from Audiobookshelf: %1"), r.failed))
    end
    local dialog
    local function choose(fn)
        return function()
            UIManager:close(dialog)
            fn()
        end
    end
    local buttons = {}
    if #r.plans > 0 then
        table.insert(buttons, {{
            text = _("Show changes"),
            callback = choose(function() self:showChanges() end),
        }})
        table.insert(buttons, {{
            text = T(_("Update %1 books"), #r.plans),
            callback = choose(function() self:apply(false) end),
        }})
    end
    if #r.all > 0 then
        table.insert(buttons, {{
            text = #r.plans > 0 and T(_("Update %1 books and all covers"), #r.plans)
                or T(_("Update covers of %1 books"), #r.all),
            callback = choose(function() self:apply(true) end),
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

function MetadataSyncUI:showChanges()
    local lines = {}
    for __, plan in ipairs(self.result.plans) do
        local fields = {}
        for _, key in ipairs(MetadataSync.PROPS) do
            if plan.changes[key] then table.insert(fields, FIELD_NAMES[key]) end
        end
        local name = plan.path:match("([^/]+)$")
        local line = T(_("%1\n    %2"), name, table.concat(fields, ", "))
        local title_change = plan.changes.title
        if title_change and title_change.to then
            line = line .. "\n    " .. T(_("title → %1"), title_change.to)
        end
        table.insert(lines, line)
    end
    -- a scrolling list: a dialog title doesn't scroll, and a long list
    -- would push the buttons off screen
    local dialog
    local closing_by_button = false
    dialog = TextViewer:new{
        title = T(_("Changes for %1 books"), #self.result.plans),
        text = table.concat(lines, "\n\n"),
        show_menu = false,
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
        }},
    }
    self.dialog = dialog
    UIManager:show(dialog)
end

function MetadataSyncUI:apply(with_covers)
    local r = self.result
    local updated, failed = 0, 0
    local covers = { updated = 0, kept = 0, failed = 0, no_cover = 0 }
    local tmp_dir = DataStorage.getDataDir and DataStorage:getDataDir() or DataStorage:getSettingsDir()
    local shown = InfoMessage:new{ text = _("Updating metadata…") }
    UIManager:show(shown)
    repaint()
    local touched = {}
    for __, plan in ipairs(r.plans) do
        local ok, outcome = MetadataSync.applyBook(plan, self.ui)
        if ok and outcome ~= "unchanged" then
            updated = updated + 1
            touched[plan.path] = true
        elseif not ok then
            failed = failed + 1
        end
    end
    if with_covers then
        for i, plan in ipairs(r.all) do
            if i % 5 == 0 then
                UIManager:close(shown)
                shown = InfoMessage:new{ text = T(_("Updating covers: %1 of %2"), i, #r.all) }
                UIManager:show(shown)
                repaint()
            end
            local outcome = MetadataSync.applyCover(plan, tmp_dir, self.ui)
            covers[outcome] = covers[outcome] + 1
            if outcome == "updated" then touched[plan.path] = true end
        end
    end
    UIManager:close(shown)

    -- the file browser and cover browser show the new metadata
    for path in pairs(touched) do
        UIManager:broadcastEvent(Event:new("InvalidateMetadataCache", path))
    end
    if next(touched) then
        UIManager:broadcastEvent(Event:new("BookMetadataChanged"))
    end

    local lines = { T(_("Updated metadata for %1 books."), updated) }
    if failed > 0 then
        table.insert(lines, T(_("Could not write metadata for %1 books."), failed))
    end
    if with_covers then
        table.insert(lines, T(_("Covers updated: %1"), covers.updated))
        if covers.kept > 0 then
            table.insert(lines, T(_("Your own covers kept: %1"), covers.kept))
        end
        if covers.no_cover > 0 then
            table.insert(lines, T(_("No cover on Audiobookshelf: %1"), covers.no_cover))
        end
        if covers.failed > 0 then
            table.insert(lines, T(_("Covers that could not be downloaded: %1"), covers.failed))
        end
    end
    table.insert(lines, "")
    table.insert(lines, _("Any field can be reset in Book information."))
    self.summary = { updated = updated, failed = failed, covers = covers }
    UIManager:show(InfoMessage:new{ text = table.concat(lines, "\n") })
end

return MetadataSyncUI
