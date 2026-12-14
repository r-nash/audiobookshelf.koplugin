local T = require("ffi/util").template
local JSON = require("json")
local http = require("socket.http")
local ltn12 = require("ltn12")
local socketutil = require("socketutil")
local socket = require("socket")
local logger = require("logger")
local RenderImage = require("ui/renderimage")
local util = require("util")
local Settings = require("audiobookshelf/settings")

local VERSION = require("audiobookshelf_version")

local AudiobookshelfApi = {
    -- search results asked for; the server can't page past them
    SEARCH_LIMIT = 500,
}

-- Execute an API request and return response body and code
-- opts: { method, path, body, timeout_block, timeout_total, sink }
function AudiobookshelfApi:request(opts)
    local server, token = Settings:getServer(), Settings:getToken()
    if not server or not token then
        return nil, nil, "not_configured"
    end

    local sink = opts.sink or {}
    local use_table_sink = not opts.sink

    local headers = {
        ["Authorization"] = "Bearer " .. token,
        ["User-Agent"] = T("audiobookshelf.koplugin/%1", table.concat(VERSION, ".")),
    }
    if opts.body then
        headers["Content-Type"] = "application/json"
        headers["Content-Length"] = #opts.body
    end

    local request = {
        url = server .. opts.path,
        method = opts.method or "GET",
        headers = headers,
        sink = use_table_sink and ltn12.sink.table(sink) or opts.sink,
    }
    if opts.body then
        request.source = ltn12.source.string(opts.body)
    end

    if opts.timeout_block then
        socketutil:set_timeout(opts.timeout_block, opts.timeout_total)
    else
        socketutil:set_timeout()
    end

    local ok, code, _, status = pcall(function() return socket.skip(1, http.request(request)) end)
    socketutil:reset_timeout()

    -- on failure http.request returns nil and an error message rather than
    -- raising, so a non-numeric code is a network error too
    if not ok or type(code) ~= "number" then
        logger.dbg("AudiobookshelfApi: network error:", opts.path, code)
        return nil, nil, "network_error"
    end

    local response = use_table_sink and table.concat(sink) or nil
    return response, code, status
end

-- Execute a GET request and decode JSON response
function AudiobookshelfApi:get(path, opts)
    opts = opts or {}
    opts.path = path
    opts.method = "GET"
    local response, code, status = self:request(opts)

    if not response then
        -- status is "network_error" or "not_configured"
        logger.warn("AudiobookshelfApi: request failed:", path, status)
        return nil, status
    end
    if code == 200 and response ~= "" then
        local ok, result = pcall(JSON.decode, response, JSON.decode.simple)
        if not ok or type(result) ~= "table" then
            logger.warn("AudiobookshelfApi: invalid JSON from", path)
            return nil, "api_error"
        end
        return result, code
    end
    if code == 404 then
        return nil, "not_found"
    end
    logger.warn("AudiobookshelfApi:", path, status or code)
    logger.warn("AudiobookshelfApi: error:", response)
    return nil, "api_error"
end

function AudiobookshelfApi:getLibraries()
    local result = self:get("/api/libraries")
    return result and result.libraries
end

function AudiobookshelfApi:getLibraryItems(id)
    -- "ebooks." + base64("ebook") url-encoded to filter for ebooks only
    local filters = "ebooks.ZWJvb2s%3D"
    local result = self:get("/api/libraries/" .. id .. "/items?filter=" .. filters .. "&sort=media.metadata.title&limit=0")
    return result and result.results
end

-- opts: as for get (e.g. shorter timeouts where the reader waits on it)
function AudiobookshelfApi:getLibraryItem(id, opts)
    return self:get("/api/items/" .. id .. "?expanded=1", opts)
end

-- Downloads into a temporary file and only replaces the target once the
-- server answered 200, so a failed download never destroys an existing file
-- or leaves an error page behind as a book.
function AudiobookshelfApi:downloadFile(id, ino, filename, local_path)
    local target = (local_path:sub(-1) == "/" and local_path or local_path .. "/") .. filename
    local part = target .. ".part"
    local outfile, err = io.open(part, "wb")
    if not outfile then
        logger.warn("AudiobookshelfApi: cannot open local file for writing:", part, err)
        return nil
    end

    local _, code = self:request({
        path = "/api/items/" .. id .. "/file/" .. ino .. "/download",
        sink = ltn12.sink.file(outfile),
        timeout_block = socketutil.FILE_BLOCK_TIMEOUT,
        timeout_total = socketutil.FILE_TOTAL_TIMEOUT,
    })
    -- the sink closes the file at end of stream, but not on an early error
    if io.type(outfile) == "file" then
        outfile:close()
    end

    if code ~= 200 then
        logger.warn("AudiobookshelfApi: cannot download file:", id, ino, code)
        os.remove(part)
        return code
    end
    -- rename replaces an existing target on Linux, which KOReader runs on.
    -- If it can't, move the old file aside first and put it back on failure,
    -- so the old file is never deleted before the new one is in place.
    local renamed, rename_err = os.rename(part, target)
    if not renamed then
        local old = target .. ".old"
        os.remove(old)
        local moved_aside = os.rename(target, old)
        renamed, rename_err = os.rename(part, target)
        if renamed then
            if moved_aside then os.remove(old) end
        else
            if moved_aside then os.rename(old, target) end
            logger.warn("AudiobookshelfApi: cannot move download into place:", target, rename_err)
            os.remove(part)
            return nil
        end
    end
    return code
end

function AudiobookshelfApi:getLibraryItemCover(id)
    -- JPEG: every KOReader build decodes it
    local response, code = self:request({ path = "/api/items/" .. id .. "/cover?format=jpeg" })
    if code == 200 and response and response ~= "" then
        return RenderImage:renderImageData(response, #response)
    end
    logger.warn("AudiobookshelfApi: cannot get cover", id, code)
    return nil
end

-- Saves the item's cover as a JPEG file. Returns true on success.
function AudiobookshelfApi:downloadCover(id, path)
    local outfile = io.open(path, "wb")
    if not outfile then
        logger.warn("AudiobookshelfApi: cannot open cover file for writing:", path)
        return false
    end
    local _, code = self:request({
        path = "/api/items/" .. id .. "/cover?format=jpeg",
        sink = ltn12.sink.file(outfile),
        timeout_block = socketutil.FILE_BLOCK_TIMEOUT,
        timeout_total = socketutil.FILE_TOTAL_TIMEOUT,
    })
    if io.type(outfile) == "file" then
        outfile:close()
    end
    if code ~= 200 then
        logger.warn("AudiobookshelfApi: cannot download cover:", id, code)
        os.remove(path)
        return false
    end
    return true
end

function AudiobookshelfApi:getSearchResults(id, search_query)
    -- The server's search ignores the ebook filter and returns 12 results
    -- unless told otherwise; callers keep only items with an ebook file. The
    -- limit can't be paged past, so it is generous.
    local path = "/api/libraries/" .. id .. "/search?q=" .. util.urlEncode(search_query)
        .. "&limit=" .. self.SEARCH_LIMIT
    return self:get(path)
end

-- All of the user's progress, keyed by library item id, from one request.
-- Returns nil if it can't be fetched.
function AudiobookshelfApi:getAllProgress()
    local me = self:get("/api/me")
    if not me or type(me.mediaProgress) ~= "table" then
        return nil
    end
    local map = {}
    for __, p in ipairs(me.mediaProgress) do
        -- skip podcast episodes; books have no episodeId
        if p.libraryItemId and not p.episodeId then
            map[p.libraryItemId] = p
        end
    end
    return map
end

-- Whether the library item exists: true, false (404), or nil and the error
-- if the server can't say.
function AudiobookshelfApi:itemExists(id)
    local item, err = self:get("/api/items/" .. id, { timeout_block = 3, timeout_total = 6 })
    if item then return true end
    if err == "not_found" then return false end
    return nil, err
end

function AudiobookshelfApi:getProgress(library_item_id)
    return self:get("/api/me/progress/" .. library_item_id, { timeout_block = 3, timeout_total = 6 })
end

function AudiobookshelfApi:updateProgress(library_item_id, progress_data)
    local body = JSON.encode(progress_data)
    local response, code, status = self:request({
        path = "/api/me/progress/" .. library_item_id,
        method = "PATCH",
        body = body,
        timeout_block = 3,
        timeout_total = 6,
    })

    if not response then
        logger.warn("AudiobookshelfApi: updateProgress failed:", status)
        return nil, status
    end
    -- the server answers a successful update with a plain "OK", not JSON
    if code == 200 then
        return true
    end
    logger.warn("AudiobookshelfApi: cannot update progress", library_item_id, code)
    logger.warn("AudiobookshelfApi: error:", response)
    if code == 404 then
        -- the item is gone from the server (deleted, or another server)
        return nil, "not_found"
    end
    return nil, "api_error"
end

return AudiobookshelfApi
