-- "Jump to audiobook position": moves the open book to where you are in the
-- audiobook, after asking.
--
-- Time in the audio doesn't map onto pages, so the audiobook's current
-- chapter is looked up in the book's table of contents (by title, or by
-- chapter number), and the position within that chapter is carried over
-- proportionally. Only if no chapter matches is the page estimated from the
-- audiobook's overall percentage, which front matter and appendices in the
-- ebook can put off by a chapter or more; the prompt says which it is, and
-- warns when a matched chapter is far from where the percentage points
-- (e.g. audio tracks named "01", "02" that aren't the book's chapters).
--
-- The jump only moves this device. The ebook position on the server is
-- updated the usual way afterwards (page turns, close, sleep).
local AudiobookshelfApi = require("audiobookshelf/audiobookshelfapi")
local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template

local AudiobookPosition = {
    -- a matched chapter further than this (fraction of the book) from where
    -- the audiobook's overall percentage points is shown with a warning
    DOUBT_DISTANCE = 0.15,
}

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- lower case (ASCII), apostrophes dropped, other ASCII punctuation as
-- spaces; letters outside ASCII are kept as they are
local function norm(s)
    s = tostring(s or ""):lower():gsub("\226\128\153", ""):gsub("'", "")
    s = s:gsub("[^%w\128-\255]+", " ")
    return trim(s)
end

-- A chapter title's parts: the whole title, its chapter number if it is
-- written as one ("Chapter 5", "Ch. 5", "5. Title", "5: Title", "5) Title",
-- or just "5"), and the title without that number. A title that merely
-- starts with a number ("10 Years Later", "1984") has no chapter number.
function AudiobookPosition.titleKeys(title)
    local raw = trim(tostring(title or ""):lower())
    local num, rest = raw:match("^chapter%s+(%d+)(.*)$")
    if not num then num, rest = raw:match("^ch%.?%s*(%d+)(.*)$") end
    if not num then num, rest = raw:match("^(%d+)%s*[%.:%)](.*)$") end
    if not num then num, rest = raw:match("^(%d+)()$") end
    if num then
        rest = type(rest) == "string" and norm(rest) or ""
    else
        rest = norm(raw)
    end
    return { full = norm(raw), number = num and tonumber(num), rest = rest ~= "" and rest or nil }
end

-- The index of the table of contents entry for an audiobook chapter title,
-- or nil. Tried in turn, each only if exactly one entry fits: the same
-- title, the same title without its number, the same chapter number.
-- Returns also how it matched: "title" or "number".
function AudiobookPosition.matchChapter(title, toc)
    local a = AudiobookPosition.titleKeys(title)
    if a.full == "" or type(toc) ~= "table" then return nil end
    local keys = {}
    for i, entry in ipairs(toc) do keys[i] = AudiobookPosition.titleKeys(entry.title) end
    local function unique(fits)
        local found
        for i, b in ipairs(keys) do
            if fits(b) then
                if found then return nil end
                found = i
            end
        end
        return found
    end
    local i = unique(function(b) return b.full == a.full end)
        or (a.rest and unique(function(b) return b.rest == a.rest end))
    if i then return i, "title" end
    i = a.number and unique(function(b) return b.number == a.number end)
    if i then return i, "number" end
    return nil
end

-- Where you are in the audiobook: time (seconds) and fraction of the whole.
-- The fraction comes from the time and the audiobook's duration; the
-- record's own "progress" is used only without a time, since for a book
-- read to the end as an ebook it is 1 too. nil if there is no listening
-- position or no audiobook (duration 0).
function AudiobookPosition.listening(record, duration)
    if type(record) ~= "table" then return nil end
    duration = tonumber(duration)
    if not duration or duration ~= duration or duration <= 0 then return nil end
    local time = tonumber(record.currentTime)
    if time and (time ~= time or time <= 0) then time = nil end
    if time then
        return { time = math.min(time, duration), fraction = math.min(1, time / duration) }
    end
    local fraction = tonumber(record.progress)
    if fraction and (fraction ~= fraction or fraction <= 0) then fraction = nil end
    if not fraction then return nil end
    return { time = math.min(1, fraction) * duration, fraction = math.min(1, fraction) }
end

-- The audio chapter at a time. At or past the end of the last chapter, the
-- last one (you finished it).
function AudiobookPosition.chapterAt(chapters, time)
    if type(chapters) ~= "table" or not time then return nil end
    local last
    for __, ch in ipairs(chapters) do
        local s, e = tonumber(ch.start), tonumber(ch["end"])
        if s and e and e > s then
            if time >= s and time < e then return ch end
            last = ch
        end
    end
    if last and time >= tonumber(last["end"]) then return last end
    return nil
end

-- The page to jump to. Returns { page, ebook_chapter, audio_chapter,
-- into (seconds into the audio chapter), estimated (no chapter matched),
-- estimate_page, doubtful (matched far from the percentage) }, or nil.
function AudiobookPosition.target(listening, chapters, toc, total_pages)
    if not listening or not total_pages or total_pages < 1 then return nil end
    local estimate_page = math.max(1, math.min(total_pages, math.floor(listening.fraction * total_pages + 0.5)))
    local ch = AudiobookPosition.chapterAt(chapters, listening.time)
    if ch then
        local i, how = AudiobookPosition.matchChapter(ch.title, toc)
        local start = i and tonumber(toc[i].page)
        if start then
            -- the chapter ends where the next entry at its level or above starts
            local depth = tonumber(toc[i].depth) or 1
            local next_page = total_pages + 1
            for j = i + 1, #toc do
                local p = tonumber(toc[j].page)
                if p and p >= start and (tonumber(toc[j].depth) or 1) <= depth then
                    next_page = p
                    break
                end
            end
            local s, e = tonumber(ch.start), tonumber(ch["end"])
            local within = math.max(0, math.min(1, (listening.time - s) / (e - s)))
            local page = start + math.floor(within * (next_page - start))
            page = math.max(start, math.min(page, math.max(start, next_page - 1), total_pages))
            return { page = page, ebook_chapter = toc[i].title, audio_chapter = ch.title,
                into = math.max(0, listening.time - s), matched_by = how, estimate_page = estimate_page,
                doubtful = math.abs(page - estimate_page) > AudiobookPosition.DOUBT_DISTANCE * total_pages }
        end
    end
    return { page = estimate_page, audio_chapter = ch and ch.title, estimated = true,
        fraction = listening.fraction }
end

local function clock(seconds)
    seconds = math.floor(seconds or 0)
    local h, m, s = math.floor(seconds / 3600), math.floor(seconds / 60) % 60, seconds % 60
    if h > 0 then return string.format("%d:%02d:%02d", h, m, s) end
    return string.format("%d:%02d", m, s)
end

local function info(text)
    UIManager:show(InfoMessage:new{ text = text, timeout = 3 })
end

-- The prompt's text for a target, with the current page.
function AudiobookPosition.promptText(target, current)
    if not target.estimated then
        local text = T(_("Audiobook: %1, %2 in.\nThis book: %3."),
            target.audio_chapter, clock(target.into), target.ebook_chapter)
        if target.doubtful then
            text = text .. "\n\n" .. T(_("That's far from where the audiobook's overall position points (about page %1), so its chapters may not be the book's. Check before jumping."),
                target.estimate_page)
        end
        return text .. "\n\n" .. T(_("Jump from page %1 to page %2?"), current, target.page)
    end
    local pct = math.floor(target.fraction * 100)
    local text
    if target.audio_chapter then
        text = T(_("Audiobook: %1 (%2% of the book)."), target.audio_chapter, pct) .. "\n\n"
            .. _("No chapter of this book matches the audiobook's, so the page is estimated from the percentage and may be off by a chapter or more.")
    else
        text = T(_("Audiobook: %1% of the book."), pct) .. "\n\n"
            .. _("The audiobook has no chapter at this point, so the page is estimated from the percentage and may be off by a chapter or more.")
    end
    return text .. "\n\n" .. T(_("Jump from page %1 to about page %2?"), current, target.page)
end

-- Fetches the audiobook and the listening position, and asks before jumping.
function AudiobookPosition.offer(ui, mapping)
    if not ui or not ui.document or not mapping then return end
    local id = mapping.library_item_id
    local item, item_err = AudiobookshelfApi:getLibraryItem(id, { timeout_block = 5, timeout_total = 15 })
    if not item then
        info(item_err == "not_found"
            and _("This book is no longer on the server. Link it again to keep syncing it.")
            or _("Could not fetch the audiobook from the server."))
        return
    end
    local media = type(item.media) == "table" and item.media or {}
    local chapters = type(media.chapters) == "table" and media.chapters or {}
    local duration = tonumber(media.duration)
    if (not duration or duration <= 0) and #chapters > 0 then
        duration = tonumber(chapters[#chapters]["end"])
    end
    if not duration or duration <= 0 then
        info(_("This book has no audiobook on the server."))
        return
    end
    local record, err = AudiobookshelfApi:getProgress(id)
    if not record and err ~= "not_found" then
        info(_("Could not fetch progress from server."))
        return
    end
    local listening = AudiobookPosition.listening(record, duration)
    if not listening then
        info(_("No audiobook listening position on the server for this book."))
        return
    end
    local toc = {}
    if ui.toc then
        pcall(function() ui.toc:fillToc() end)
        toc = ui.toc.toc or {}
    end
    local ok, current, total = pcall(function()
        return ui:getCurrentPage(), ui.document:getPageCount()
    end)
    if not ok or not current or not total then return end
    local target = AudiobookPosition.target(listening, chapters, toc, total)
    if not target then return end
    logger.info("AudiobookPosition: audio", listening.time, listening.fraction, "->", target.page,
        target.estimated and "(estimated)" or target.ebook_chapter, target.doubtful and "(doubtful)" or "")
    if target.page == current then
        info(T(_("Already at the audiobook position (page %1)."), current))
        return
    end
    UIManager:show(ConfirmBox:new{
        text = AudiobookPosition.promptText(target, current),
        ok_text = _("Jump"),
        ok_callback = function()
            local Event = require("ui/event")
            ui:handleEvent(Event:new("GotoPage", target.page))
        end,
    })
end

return AudiobookPosition
