-- Downloads the main ebook file of several books into one folder, linking
-- each one for progress sync. Existing files are never overwritten:
-- - the same book, already downloaded and linked there: skipped
-- - another linked book with the same filename: saved as "name (2).ext"
-- - an unlinked file with the same name: reported, not downloaded, since it
--   may be this book from elsewhere and a second copy would be clutter
local AudiobookshelfApi = require("audiobookshelf/audiobookshelfapi")
local BookMapping = require("audiobookshelf/bookmapping")
local logger = require("logger")
local util = require("util")

local BatchDownload = {}

local function fileExists(filepath)
    local f = io.open(filepath, "rb")
    if f then
        f:close()
        return true
    end
    return false
end

-- "name.ext" -> "name (n).ext"
local function numberedName(filename, n)
    local base, ext = filename:match("^(.*)(%.[^./]+)$")
    if not base or base == "" then
        return filename .. " (" .. n .. ")"
    end
    return base .. " (" .. n .. ")" .. ext
end

local function joinPath(dir, name)
    if dir:sub(-1) == "/" then
        return dir .. name
    end
    return dir .. "/" .. name
end

-- books: list of { id = library item id, title = string }.
-- on_progress(index, count, title) is called before each book.
-- Returns { downloaded, skipped, name_taken, no_ebook, failed }, each a list
-- of the books given.
function BatchDownload.run(books, dir, on_progress)
    local result = { downloaded = {}, skipped = {}, name_taken = {}, no_ebook = {}, failed = {} }
    for i, book in ipairs(books) do
        local title = book.title or book.id
        if on_progress then
            on_progress(i, #books, title)
        end
        local info = AudiobookshelfApi:getLibraryItem(book.id)
        local ebook = info and info.media and info.media.ebookFile
        if not info then
            table.insert(result.failed, book)
        elseif not ebook or not ebook.ino then
            table.insert(result.no_ebook, book)
        else
            local filename = ebook.metadata and ebook.metadata.filename
            if not filename or filename == "" then
                filename = title .. "." .. (ebook.ebookFormat or "epub")
            end
            local item_id = info.id or book.id
            local safe_filename = util.getSafeFilename(filename, dir, 230)
            local full_path = joinPath(dir, safe_filename)
            local outcome = "download"
            if fileExists(full_path) then
                local existing = BookMapping:getMapping(full_path)
                if existing and existing.library_item_id == item_id then
                    outcome = "skipped"
                elseif existing then
                    -- another book's file has this name: pick a free numbered name
                    outcome = "name_taken"
                    for n = 2, 99 do
                        local candidate = util.getSafeFilename(numberedName(filename, n), dir, 230)
                        local candidate_path = joinPath(dir, candidate)
                        local other = fileExists(candidate_path) and BookMapping:getMapping(candidate_path)
                        if not fileExists(candidate_path) then
                            safe_filename, full_path, outcome = candidate, candidate_path, "download"
                            break
                        elseif other and other.library_item_id == item_id then
                            outcome = "skipped"
                            break
                        end
                    end
                else
                    outcome = "name_taken"
                end
            end
            if outcome == "skipped" then
                table.insert(result.skipped, book)
            elseif outcome == "name_taken" then
                table.insert(result.name_taken, book)
            else
                local code = AudiobookshelfApi:downloadFile(item_id, ebook.ino, safe_filename,
                    dir:sub(-1) == "/" and dir:sub(1, -2) or dir)
                if code == 200 then
                    local media_title = info.media.metadata and info.media.metadata.title or title
                    BookMapping:setMapping(full_path, item_id, ebook.ino, media_title)
                    table.insert(result.downloaded, book)
                else
                    logger.warn("BatchDownload: failed", book.id, code)
                    table.insert(result.failed, book)
                end
            end
        end
    end
    return result
end

return BatchDownload
