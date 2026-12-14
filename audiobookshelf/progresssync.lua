local AudiobookshelfApi = require("audiobookshelf/audiobookshelfapi")
local BookMapping = require("audiobookshelf/bookmapping")
local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template

-- How this device and the server stay in step
--
-- For each linked book the link remembers two numbers:
--   server_percent  the ebook position the server held when this device last
--                   wrote it or saw it (pushed, pulled, applied, in sync)
--   synced_percent  this device's own position at that moment
--
-- "The server changed elsewhere" means its ebook position is no longer
-- server_percent. Only the ebook position counts: listening to the audiobook
-- updates the server record (and its lastUpdate) but not ebookProgress, so
-- it never looks like a change. Positions are compared, not clocks, so a
-- wrong device clock doesn't matter either.
--
-- Automatic pushes (page turns, closing the book, sleep) never overwrite a
-- change made elsewhere: they read the server first and push only if it is
-- unchanged. Otherwise they leave it, and you're asked: while reading, or the
-- next time the book is opened or Wi-Fi reconnects.
local ProgressSync = {
    MIN_SYNC_INTERVAL = 25,
    DEFAULT_PAGE_THRESHOLD = 5,
    -- push this long after the last page turn, so it runs while you read a
    -- page rather than when you turn one
    IDLE_PUSH_DELAY = 10,
    -- after an automatic sync fails, don't retry automatically for this long,
    -- so an unreachable server can't stall reading every few pages
    FAILURE_BACKOFF = 600,
    -- an automatic check within this long of the last one is skipped (opening
    -- a book, waking and Wi-Fi reconnecting often come together)
    CHECK_INTERVAL = 30,

    ui = nil,
    last_sync_time = 0,
    last_check_time = nil,
    page_turn_count = 0,
    current_mapping = nil,
    backoff_until = 0,
    prompt = nil,
    deferred_server_percent = nil,
}

-- Automatic syncs only run when Wi-Fi is already connected: they never turn
-- Wi-Fi on or show a connection prompt, and they stay quiet after a recent
-- failure. "Connected" rather than KOReader's isOnline(), which looks up an
-- internet host: the server may be on a home network without internet, and
-- that lookup can block.
function ProgressSync:canAutoSync()
    if os.time() < self.backoff_until then
        return false
    end
    if NetworkMgr.isConnected then
        return NetworkMgr:isConnected()
    end
    return NetworkMgr:isOnline()
end

function ProgressSync:noteResult(ok, err)
    if ok then
        self.backoff_until = 0
    elseif err == "network_error" or err == "api_error" then
        self.backoff_until = os.time() + self.FAILURE_BACKOFF
    end
end

function ProgressSync:clearSession()
    self:cancelScheduledPush()
    self:closePrompt()
    self.last_sync_time = 0
    self.last_check_time = nil
    self.page_turn_count = 0
    self.current_mapping = nil
    self.deferred_server_percent = nil
    self.item_gone = nil
end

function ProgressSync:init(ui)
    self:clearSession()
    self.ui = ui
end

function ProgressSync:reset()
    self:clearSession()
    self.ui = nil
end

function ProgressSync:loadMappingForDocument()
    if not self.ui or not self.ui.document then
        return nil
    end
    local filepath = self.ui.document.file
    self.current_mapping = BookMapping:getMapping(filepath, true)
    -- linked (again): whatever was found about the previous link is moot
    self.item_gone = nil
    return self.current_mapping
end

function ProgressSync:calculateProgress()
    if not self.ui or not self.ui.document then
        return nil
    end

    -- KOReader's own reading percentage: the same figure as its status bar,
    -- and more precise than page / total for reflowable books.
    local ok, current, total, percent = pcall(function()
        local reader = self.ui.document.info.has_pages and self.ui.paging or self.ui.rolling
        return self.ui:getCurrentPage(), self.ui.document:getPageCount(), reader:getLastPercent()
    end)

    if not ok or not current or not total or total == 0 then
        logger.warn("ProgressSync: failed to calculate progress")
        return nil
    end
    if type(percent) ~= "number" or percent ~= percent then
        percent = current / total
    end
    percent = math.max(0, math.min(1, percent))

    return {
        page = current,
        total_pages = total,
        percent = math.floor(percent * 10000 + 0.5) / 10000,
        timestamp = os.time(),
    }
end

-- The ebook reading position on the server, or nil if there is none. The
-- record's "progress" field is the audiobook's listening position, which
-- doesn't match a position in the ebook, so it is never used here. The
-- server creates records with ebookProgress 0 when you only listen, so 0
-- also counts as no ebook position.
local function serverEbookPercent(server_progress)
    local percent = server_progress and tonumber(server_progress.ebookProgress)
    if not percent or percent ~= percent or percent <= 0 then
        return nil
    end
    return math.min(1, percent)
end

local function samePercent(a, b)
    return a ~= nil and b ~= nil and math.abs(a - b) < 0.0001
end

function ProgressSync:currentLink()
    return self.ui and self.ui.document and BookMapping:getMapping(self.ui.document.file)
end

-- Record that the server holds server_percent and this device is at
-- local_percent, in step. nil for either means "unknown".
function ProgressSync:remember(server_percent, local_percent)
    if not self.ui or not self.ui.document then return end
    BookMapping:setServerState(self.ui.document.file, server_percent, local_percent)
end

-- "changed": the server's ebook position differs from the one remembered,
-- or was removed (Audiobookshelf's "Discard progress"; listening never sets
-- it back to 0). "unknown": nothing is remembered (e.g. a new link).
-- "same": unchanged. A position this device sent without hearing back
-- (attempted_percent) counts as its own. A server with no ebook position
-- and nothing remembered counts as "same": there's nothing to lose.
function ProgressSync:serverState(server_percent)
    local link = self:currentLink()
    local remembered = link and tonumber(link.server_percent)
    local attempted = link and tonumber(link.attempted_percent)
    if not server_percent then
        if remembered and remembered > 0 then return "changed" end
        return "same"
    end
    if samePercent(server_percent, attempted) then return "same" end
    if not remembered then return "unknown" end
    if samePercent(server_percent, remembered) then return "same" end
    return "changed"
end

function ProgressSync:shouldSync()
    local now = os.time()
    if now - self.last_sync_time < self.MIN_SYNC_INTERVAL then
        return false
    end
    return true
end

-- blocking: skip the 25 s debounce (used for close, sleep and manual pushes).
-- automatic: a push nobody asked for (page turns, close, sleep). It is
-- skipped when this device hasn't moved since it was last in step, and when
-- the server's ebook position changed elsewhere (callback gets "conflict").
function ProgressSync:pushProgress(blocking, callback, automatic)
    if not self.current_mapping then
        logger.dbg("ProgressSync: no mapping, skipping push")
        if callback then callback(false, "no_mapping") end
        return
    end

    if not self:shouldSync() and not blocking then
        logger.dbg("ProgressSync: debounced, skipping push")
        if callback then callback(false, "debounced") end
        return
    end

    local local_progress = self:calculateProgress()
    if not local_progress then
        if callback then callback(false, "no_progress") end
        return
    end
    local item_id = self.current_mapping.library_item_id

    if automatic then
        if self.item_gone then
            if callback then callback(false, "not_found") end
            return
        end
        if self.prompt then
            -- waiting for your answer: don't write behind it
            if callback then callback(false, "prompt_open") end
            return
        end
        local link = self:currentLink() or {}
        if samePercent(tonumber(link.synced_percent), local_progress.percent) then
            logger.dbg("ProgressSync: position unchanged since last sync, skipping push")
            if callback then callback(false, "unchanged") end
            return
        end
        local server, err = AudiobookshelfApi:getProgress(item_id)
        if not server and err ~= "not_found" then
            self:noteResult(false, err)
            if callback then callback(false, err) end
            return
        end
        local server_percent = serverEbookPercent(server)
        local state = self:serverState(server_percent)
        if state ~= "same" then
            if samePercent(server_percent, local_progress.percent) then
                -- already there, e.g. pushed by this device without hearing back
                self:remember(server_percent, local_progress.percent)
                if callback then callback(false, "in_sync") end
                return
            end
            logger.info("ProgressSync: server position", state, "- not overwriting it")
            if callback then callback(false, "conflict", server) end
            return
        end
    end

    local progress_data = {
        ebookProgress = local_progress.percent,
    }
    -- Only ever report "finished". Sending isFinished = false makes the server
    -- un-finish the book and reset the audiobook position to 0 whenever the
    -- book was already finished, e.g. after listening to it.
    if local_progress.percent >= 0.99 then
        progress_data.isFinished = true
    end

    logger.dbg("ProgressSync: pushing progress", local_progress.percent, "to", item_id)

    -- if the reply is lost but the server got it, the next check sees this
    -- position and knows it as this device's own
    BookMapping:setAttemptedPercent(self.ui.document.file, local_progress.percent)
    local result, err = AudiobookshelfApi:updateProgress(item_id, progress_data)

    self:noteResult(result, err)
    if result then
        self.last_sync_time = os.time()
        self.deferred_server_percent = nil
        self.item_gone = nil
        -- the server now holds this position (it stores ebookProgress as sent)
        BookMapping:recordPush(self.ui.document.file, local_progress.percent)
        logger.dbg("ProgressSync: push successful")
        if callback then callback(true) end
    else
        if err == "not_found" then
            self:markItemGone(local_progress.percent)
        end
        logger.dbg("ProgressSync: push failed:", err)
        if callback then callback(false, err) end
    end
end

-- The item was deleted on the server (or this is another server): nothing
-- remembered about it applies any more, so don't keep asking about a
-- position "removed" there, and stop trying for the rest of this session.
function ProgressSync:markItemGone(local_percent)
    self:remember(nil, local_percent)
    self.item_gone = true
end

function ProgressSync:showItemGone()
    UIManager:show(InfoMessage:new{
        text = _("This book is no longer on the server. Link it again to keep syncing it."),
        timeout = 3,
    })
end

-- Wi-Fi just came back: a failure moments ago (e.g. the check right after
-- waking, before the network was really up) shouldn't hold off syncing now.
-- An older one stands, so a server that's out of reach (away from home)
-- isn't tried on every reconnect.
function ProgressSync:onNetworkConnected()
    local failed_at = self.backoff_until - self.FAILURE_BACKOFF
    if self.backoff_until > 0 and os.time() - failed_at < 60 then
        self.backoff_until = 0
    end
end

function ProgressSync:pullProgress(callback)
    if not self.current_mapping then
        logger.dbg("ProgressSync: no mapping, skipping pull")
        if callback then callback(false, "no_mapping") end
        return
    end

    logger.dbg("ProgressSync: pulling progress for", self.current_mapping.library_item_id)

    local server_progress, err = AudiobookshelfApi:getProgress(self.current_mapping.library_item_id)

    if err == "not_found" then
        logger.dbg("ProgressSync: no server progress exists")
        if callback then callback(true, nil) end
        return
    end

    self:noteResult(server_progress ~= nil, err)
    if not server_progress then
        logger.warn("ProgressSync: pull failed:", err)
        if callback then callback(false, err) end
        return
    end

    if callback then callback(true, server_progress) end
end

-- The automatic check, on opening a book and when Wi-Fi reconnects (e.g.
-- after waking). Skipped if one ran moments ago, or while a prompt waits.
-- opts.prompt: may ask when the server moved; opts.push: may push quietly.
function ProgressSync:autoCheck(opts)
    if not self.current_mapping or self.prompt or self.item_gone or not self:canAutoSync() then return end
    local now = os.time()
    if self.last_check_time and now - self.last_check_time < self.CHECK_INTERVAL then return end
    self.last_check_time = now
    self:checkAndPromptServerProgress(false, opts)
end

-- manual: a "Pull progress now", which reports every outcome and offers to
-- move in either direction. The automatic check (opts as for autoCheck):
--   server unchanged since last in step: push this device's position if it
--     moved (e.g. read offline), quietly; otherwise nothing
--   server changed elsewhere, or nothing remembered: ask
function ProgressSync:checkAndPromptServerProgress(manual, opts)
    opts = opts or { prompt = true, push = true }
    if manual then self.last_check_time = os.time() end
    self:pullProgress(function(success, server_progress)
        if not success then
            if manual then
                UIManager:show(InfoMessage:new{
                    text = _("Could not fetch progress from server."),
                    timeout = 3,
                })
            else
                -- failed: the next trigger (e.g. Wi-Fi coming up) may try again
                self.last_check_time = nil
            end
            return
        end

        local server_percent = serverEbookPercent(server_progress)
        local local_progress = self:calculateProgress()
        if not local_progress then
            return
        end
        local local_percent = local_progress.percent
        local state = self:serverState(server_percent)
        local link = self:currentLink() or {}
        local moved = not samePercent(tonumber(link.synced_percent), local_percent)
        -- With "auto-pull on open" off, still ask when this device has a
        -- position for an automatic push to send: those pushes wait for an
        -- answer, and without one it would never be sent.
        local may_ask = manual or opts.prompt or (opts.push and moved)

        if not manual and state == "same" then
            -- server unchanged: send this device's position if it moved
            -- (however little), else nothing. Not moved and a gap left is
            -- only rounding to a page (comics, short books): don't ask.
            if moved and opts.push and not samePercent(server_percent, local_percent) then
                logger.dbg("ProgressSync: server unchanged, this device moved: pushing")
                self:pushProgress(true)
            end
            return
        end

        if not server_percent then
            -- none on the server: removed there (Audiobookshelf's "Discard
            -- progress"), never written, or the book itself is gone
            if manual and local_percent <= 0 then
                UIManager:show(InfoMessage:new{
                    text = _("No reading progress on server yet."),
                    timeout = 2,
                })
            elseif may_ask then
                self:showClearedPrompt(manual)
            end
            return
        end

        -- within a page counts as the same place (a jump lands on a page
        -- boundary, not on the exact percentage). Not a fixed 1%: in a long
        -- book that is a whole chapter.
        local one_page = 1 / math.max(1, local_progress.total_pages)
        if math.abs(server_percent - local_percent) < one_page then
            if state ~= "same" then self:remember(server_percent, local_percent) end
            if manual then
                UIManager:show(InfoMessage:new{
                    text = _("Progress is already in sync."),
                    timeout = 2,
                })
            end
            return
        end

        if not may_ask then
            return
        end

        if not manual and self.deferred_server_percent
                and samePercent(self.deferred_server_percent, server_percent) then
            -- you chose "Later" for this very position in this session
            return
        end

        self:showPrompt(server_progress, server_percent, local_progress, state == "changed")
    end)
end

function ProgressSync:closePrompt()
    if self.prompt then
        UIManager:close(self.prompt)
        self.prompt = nil
    end
end

-- One prompt at a time. Dismissing it (tap outside, Back) is "Later": nothing
-- is written. "Keep this device's position" is a separate button.
function ProgressSync:showPrompt(server_progress, server_percent, local_progress, changed_elsewhere)
    if self.prompt then return end
    local local_percent = local_progress.percent
    local server_page = math.floor(server_percent * local_progress.total_pages)
    local server_time_str = ""
    if server_progress.lastUpdate then
        server_time_str = os.date("%Y-%m-%d %H:%M", server_progress.lastUpdate / 1000)
    end

    local message
    if server_percent > local_percent then
        message = T(_("Server is ahead of this device.\n\nThis device: page %1 (%2%)\nServer: page %3 (%4%)\nServer updated: %5\n\nJump to the server position?"),
            local_progress.page, math.floor(local_percent * 100),
            server_page, math.floor(server_percent * 100), server_time_str)
    else
        message = T(_("Server is behind this device.\n\nThis device: page %1 (%2%)\nServer: page %3 (%4%)\nServer updated: %5\n\nGo back to the server position?"),
            local_progress.page, math.floor(local_percent * 100),
            server_page, math.floor(server_percent * 100), server_time_str)
    end
    if changed_elsewhere then
        message = _("The server position was changed elsewhere since this device last synced this book.") .. "\n\n" .. message
    end

    self.prompt = ConfirmBox:new{
        text = message,
        ok_text = _("Use server"),
        cancel_text = _("Later"),
        -- may appear while reading: don't let a page-turn tap already on its
        -- way land on it
        flush_events_on_show = true,
        ok_callback = function()
            self.prompt = nil
            self:applyServerProgress(server_progress)
        end,
        -- also called when the box is dismissed: writes nothing
        cancel_callback = function()
            self.prompt = nil
            self.deferred_server_percent = server_percent
        end,
        other_buttons_first = true,
        other_buttons = {{
            {
                text = _("Keep this device's position"),
                callback = function()
                    self.prompt = nil
                    self:keepLocal(server_percent)
                end,
            },
        }},
    }
    UIManager:show(self.prompt)
end

-- shown: the server position the prompt showed (nil: none). The prompt may
-- have waited a long time (e.g. left open while the device slept), so the
-- server is read again first: if it moved meanwhile, you're asked again with
-- what it holds now, rather than overwriting it.
function ProgressSync:keepLocal(shown, on_failure)
    if not self.current_mapping then return end
    local server, err = AudiobookshelfApi:getProgress(self.current_mapping.library_item_id)
    if not server and err ~= "not_found" then
        self:noteResult(false, err)
        if on_failure then on_failure() end
        UIManager:show(InfoMessage:new{
            text = _("Could not send this device's position. You'll be asked again next time."),
            timeout = 3,
        })
        return
    end
    local now = serverEbookPercent(server)
    if now ~= shown and not samePercent(now, shown) then
        logger.info("ProgressSync: server moved while the prompt was open, asking again")
        self:checkAndPromptServerProgress(true)
        return
    end
    self:pushProgress(true, function(ok, err)
        if not ok then
            if on_failure then on_failure() end
            if err == "not_found" then
                self:showItemGone()
            else
                UIManager:show(InfoMessage:new{
                    text = _("Could not send this device's position. You'll be asked again next time."),
                    timeout = 3,
                })
            end
        end
    end)
end

-- The server has no ebook position for this book. Asked automatically when
-- it was removed since this device last synced; by "Pull progress now"
-- whenever this device has one to send. A GET of a deleted book's progress
-- also answers 404, so first make sure the book is still there.
function ProgressSync:showClearedPrompt(manual)
    if self.prompt or not self.current_mapping then return end
    if not manual and self.deferred_server_percent == 0 then return end
    local exists, err = AudiobookshelfApi:itemExists(self.current_mapping.library_item_id)
    if exists == nil then
        self:noteResult(false, err)
        if manual then
            UIManager:show(InfoMessage:new{
                text = _("Could not fetch progress from server."),
                timeout = 3,
            })
        end
        return
    end
    if not exists then
        local now = self:calculateProgress()
        self:markItemGone(now and now.percent)
        self:showItemGone()
        return
    end
    local link = self:currentLink() or {}
    local had = tonumber(link.server_percent)
    local text
    if had and had > 0 then
        text = _("The server no longer has an ebook position for this book, though this device synced one before (progress discarded, or reset to the start).\n\nSend this device's position?")
    else
        text = _("The server has no ebook position for this book yet.\n\nSend this device's position?")
    end
    self.prompt = ConfirmBox:new{
        text = text,
        ok_text = _("Send"),
        cancel_text = _("Later"),
        flush_events_on_show = true,
        ok_callback = function()
            self.prompt = nil
            -- if it can't be sent, don't ask again this session
            self:keepLocal(nil, function() self.deferred_server_percent = 0 end)
        end,
        cancel_callback = function()
            self.prompt = nil
            self.deferred_server_percent = 0
        end,
    }
    UIManager:show(self.prompt)
end

function ProgressSync:applyServerProgress(server_progress)
    if not self.ui or not self.ui.document then
        return
    end

    local server_percent = serverEbookPercent(server_progress)
    if not server_percent then
        return
    end

    logger.dbg("ProgressSync: applying server progress, going to", server_percent * 100, "%")

    local Event = require("ui/event")
    self.ui:handleEvent(Event:new("GotoPercent", server_percent * 100))
    local now = self:calculateProgress()
    -- in step: this device is wherever the jump landed (a page boundary)
    self:remember(server_percent, now and now.percent)
    self.deferred_server_percent = nil

    UIManager:show(InfoMessage:new{
        text = T(_("Moved to %1% (page %2)."), math.floor(server_percent * 100), self.ui:getCurrentPage()),
        timeout = 2,
    })
end

function ProgressSync:onPageTurn(settings)
    if not self.current_mapping then
        return
    end

    local auto_sync = settings and settings.auto_push_on_page_turn
    if auto_sync == false then
        return
    end

    self.page_turn_count = self.page_turn_count + 1

    local threshold = (settings and settings.page_threshold) or self.DEFAULT_PAGE_THRESHOLD
    -- once a push is due, keep delaying it until page turns stop for a moment
    if self.push_task or self.page_turn_count >= threshold then
        self:schedulePush()
    end
end

function ProgressSync:schedulePush()
    self:cancelScheduledPush()
    self.push_task = function()
        self.push_task = nil
        if not self.current_mapping or not self:canAutoSync() then
            return
        end
        self.page_turn_count = 0
        self:pushProgress(false, function(ok, err, server)
            -- changed elsewhere, found while reading: ask now (unless you
            -- already chose "Later" for that position)
            if err == "conflict" then
                local server_percent = serverEbookPercent(server)
                local local_progress = self:calculateProgress()
                if not server_percent then
                    self:showClearedPrompt()
                elseif local_progress
                        and not samePercent(self.deferred_server_percent, server_percent) then
                    self:showPrompt(server, server_percent, local_progress,
                        self:serverState(server_percent) == "changed")
                end
            end
        end, true)
    end
    UIManager:scheduleIn(self.IDLE_PUSH_DELAY, self.push_task)
end

function ProgressSync:cancelScheduledPush()
    if self.push_task then
        UIManager:unschedule(self.push_task)
        self.push_task = nil
    end
end

return ProgressSync
