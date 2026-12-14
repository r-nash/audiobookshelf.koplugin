-- Links books already on the device to their Audiobookshelf entries in bulk.
--
-- A folder (and its subfolders) is scanned for ebooks that aren't linked yet.
-- Each one is matched against the Audiobookshelf catalog, fetched once per
-- library:
--   match      linked after you confirm the list: the whole title and an
--              author agree, or exactly one title candidate's ebook file on
--              the server has the same name or size as the local file
--   possible   one or more candidates, but not certain (e.g. title only):
--              you pick one, search, or skip
--   none       no candidate: you can search the catalog, or skip
-- A wrong link would sync progress to the wrong book, so nothing is linked
-- without you seeing it first.
local AudiobookshelfApi = require("audiobookshelf/audiobookshelfapi")
local BookMapping = require("audiobookshelf/bookmapping")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local AutoLink = {
    -- ebook formats Audiobookshelf serves, plus others KOReader opens
    EXTENSIONS = { epub = true, pdf = true, mobi = true, azw = true, azw3 = true,
        fb2 = true, cbz = true, cbr = true, djvu = true },
    MAX_FILES = 5000,
    -- candidates checked against the server's file name and size per book
    MAX_RESOLVE = 5,
}

-- Matching ---------------------------------------------------------------------

-- Lowercase, without punctuation, brackets ("(Series #1)", "[epub]") or a
-- leading article, so "The Name of the Wind (Kingkiller #1)" and
-- "name of the wind" compare equal. Non-ASCII letters are kept as they are.
local function norm(s)
    if type(s) ~= "string" then return nil end
    s = s:lower()
    s = s:gsub("%b()", " "):gsub("%b[]", " ")
    s = s:gsub("%p", " ")
    s = s:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
    s = s:gsub("^the ", ""):gsub("^an ", ""):gsub("^a ", "")
    if s == "" then return nil end
    return s
end
AutoLink.norm = norm

-- A title and the part before its subtitle ("Title: Subtitle"). The value
-- says which: "full" or "main". A match on the main part alone only makes a
-- candidate: "Mistborn: The Final Empire" and "Mistborn: The Well of
-- Ascension" share it.
local function titleVariants(title)
    local variants = {}
    if type(title) == "string" then
        local main = norm(title:match("^(.-)%s*:") or title:match("^(.-)%s+%-%s+"))
        if main then variants[main] = "main" end
    end
    local full = norm(title)
    if full then variants[full] = "full" end
    return variants
end

local SUFFIXES = { jr = true, sr = true, ii = true, iii = true, iv = true, phd = true, md = true }
local PARTICLES = { le = true, la = true, de = true, du = true, di = true, da = true, del = true,
    van = true, von = true, der = true, den = true, ten = true, ter = true, st = true, mac = true, ["d"] = true }

local function wordsOf(s)
    local words = {}
    -- a curly apostrophe like a straight one: "O’Connor" as "O'Connor"
    local n = norm(type(s) == "string" and s:gsub("\226\128\153", "'") or nil)
    if n then for word in n:gmatch("%S+") do words[#words + 1] = word end end
    return words
end

-- The surname of one "First Last" name: its last word, skipping "Jr." and
-- the like, and initials ("Tolkien J.R.R." gives "tolkien").
local function surnameOf(name, out)
    local words = wordsOf(name)
    for i = #words, 1, -1 do
        local w = words[i]
        if #w > 1 and not SUFFIXES[w] and not PARTICLES[w] then
            out[w] = true
            return
        end
    end
end

-- The surname words of "Last, First" ("García Márquez, Gabriel", "Le Guin,
-- Ursula K."): every word before the comma except particles.
local function surnameWordsOf(last, out)
    for _i, w in ipairs(wordsOf(last)) do
        if #w > 1 and not PARTICLES[w] and not SUFFIXES[w] then out[w] = true end
    end
end

local function isSuffixOnly(piece)
    local words = wordsOf(piece)
    if #words == 0 then return true end
    for _i, w in ipairs(words) do
        if not SUFFIXES[w] then return false end
    end
    return true
end

-- Audiobookshelf's authorName: "First Last" names joined with ", ".
local function serverSurnames(authors)
    local words = {}
    if type(authors) ~= "string" then return words end
    for name in authors:gmatch("[^,]+") do
        if not isSuffixOnly(name) then surnameOf(name, words) end
    end
    return words
end

-- KOReader's authors: one name per line, "First Last" or "Last, First"
-- (filename guesses are put one part per line too). A line can also hold
-- several names ("A and B", "A & B", "A; B", "First Last, First Last").
local function localSurnames(authors)
    local words = {}
    if type(authors) ~= "string" then return words end
    for line in authors:gmatch("[^\n;&]+") do
        for piece in (line .. " and "):gmatch("(.-)%s+and%s+") do
            local parts = {}
            for part in piece:gmatch("[^,]+") do
                if not isSuffixOnly(part) then parts[#parts + 1] = part end
            end
            if #parts == 2 then
                local before, after = wordsOf(parts[1]), wordsOf(parts[2])
                local particles_then_word = #before > 0
                for i = 1, #before - 1 do
                    if not PARTICLES[before[i]] then particles_then_word = false end
                end
                -- "Antoine de": given names followed by a particle
                local trailing_particle = PARTICLES[after[#after]]
                if #before == 1 or particles_then_word or #after == 1 or trailing_particle then
                    -- "Last, First"
                    surnameWordsOf(parts[1], words)
                else
                    -- "First Last, First Last"
                    surnameOf(parts[1], words)
                    surnameOf(parts[2], words)
                end
            else
                for _i, part in ipairs(parts) do surnameOf(part, words) end
            end
        end
    end
    return words
end

-- Whether a local author string and the server's share a surname. Only
-- surnames count, so "Dan Brown" and "Dan Simmons" don't agree.
local function authorsAgree(local_authors, server_authors)
    local wa, wb = localSurnames(local_authors), serverSurnames(server_authors)
    for word in pairs(wa) do
        if wb[word] then return true end
    end
    return false
end

local function hasAny(t) return next(t) ~= nil end

-- catalog entry: { id, title, author, titles = variants }. The library list
-- doesn't include ebook file names or sizes (only the expanded item does),
-- so resolve() fetches those for a few candidates.
function AutoLink.catalogEntry(item)
    local media = item.media or {}
    local metadata = media.metadata or {}
    return {
        id = item.id,
        title = metadata.title or "",
        author = metadata.authorName or "",
        titles = titleVariants(metadata.title),
    }
end

-- What is known about a local file: { path, filename, size, title?, authors? }
-- title/authors come from KOReader, if it has read the book before.
function AutoLink.localInfo(path)
    local info = {
        path = path,
        filename = path:match("([^/]+)$"),
        size = lfs.attributes(path, "size"),
    }
    local props
    local ok, BookInfoManager = pcall(require, "bookinfomanager")
    if ok and type(BookInfoManager) == "table" and BookInfoManager.getBookInfo then
        local got, bookinfo = pcall(BookInfoManager.getBookInfo, BookInfoManager, path, false)
        if got and type(bookinfo) == "table" then props = bookinfo end
    end
    if not props then
        local has, DocSettings = pcall(require, "docsettings")
        if has and type(DocSettings) == "table" and DocSettings.hasSidecarFile then
            local got, doc_props = pcall(function()
                if DocSettings:hasSidecarFile(path) then
                    return DocSettings:open(path):readSetting("doc_props")
                end
            end)
            if got and type(doc_props) == "table" then props = doc_props end
        end
    end
    if props then
        if type(props.title) == "string" and props.title ~= "" then info.title = props.title end
        if type(props.authors) == "string" and props.authors ~= "" then info.authors = props.authors end
    end
    return info
end

-- Title guesses from the filename: "Title.epub", "Author - Title.epub",
-- "Title - Author.epub". Each guess counts as a whole title. Returns the
-- variants and the parts, to check authors.
local function filenameGuesses(filename)
    local base = filename:gsub("%.[^.]+$", ""):gsub("%.kepub$", ""):gsub("_", " ")
    local variants, parts = {}, {}
    local whole = norm(base)
    if whole then variants[whole] = "full" end
    for part in (base .. " - "):gmatch("(.-)%s+%-%s+") do
        table.insert(parts, part)
        local n = norm(part)
        if n then variants[n] = "full" end
    end
    return variants, parts
end

-- Returns status ("match" | "possible" | "none"), the matched entry or the
-- candidate list, and a short reason. A "match" needs the whole title on
-- both sides to agree, and an author to agree; anything less is "possible".
function AutoLink.match(info, catalog)
    local variants, author_hint
    if info.title then
        variants = titleVariants(info.title)
        author_hint = info.authors
    else
        local parts
        variants, parts = filenameGuesses(info.filename)
        -- each part on its own line, so "Mistborn - Sanderson" isn't read
        -- as "Mistborn, Sanderson" (surname first)
        author_hint = table.concat(parts, "\n")
    end
    local candidates, whole = {}, {}
    for _, entry in ipairs(catalog) do
        local hit, full_hit = false, false
        for v, kind in pairs(variants) do
            local entry_kind = entry.titles[v]
            if entry_kind then
                hit = true
                if kind == "full" and entry_kind == "full" then full_hit = true end
            end
        end
        if hit then
            table.insert(candidates, entry)
            if full_hit then table.insert(whole, entry) end
        end
    end
    if #candidates == 0 then
        return "none", {}, nil
    end
    local agreeing = {}
    if author_hint and author_hint ~= "" then
        for _, entry in ipairs(whole) do
            if authorsAgree(author_hint, entry.author) then
                table.insert(agreeing, entry)
            end
        end
    end
    if #agreeing == 1 then return "match", agreeing[1], "title and author" end
    -- whole-title candidates first
    local ordered, seen = {}, {}
    for _, list in ipairs({ agreeing, whole, candidates }) do
        for _, entry in ipairs(list) do
            if not seen[entry] then seen[entry] = true; table.insert(ordered, entry) end
        end
    end
    return "possible", ordered, "title"
end

-- For a possible match, compare the local file with each candidate's ebook
-- file on the server (name or exact size). One request per candidate, so
-- only for a few. Returns the single confirmed entry, or nil.
function AutoLink.resolve(info, candidates)
    if #candidates > AutoLink.MAX_RESOLVE then return nil end
    local confirmed = {}
    for _, entry in ipairs(candidates) do
        if not entry.ebook_filename then
            local item = AudiobookshelfApi:getLibraryItem(entry.id)
            local ebook = item and item.media and item.media.ebookFile
            if ebook and ebook.metadata then
                entry.ebook_filename = ebook.metadata.filename
                entry.ebook_size = ebook.metadata.size
            end
        end
        local same_name = entry.ebook_filename and entry.ebook_filename:lower() == info.filename:lower()
        local same_size = entry.ebook_size and info.size and entry.ebook_size == info.size
        if same_name or same_size then
            table.insert(confirmed, entry)
        end
    end
    if #confirmed == 1 then return confirmed[1] end
    return nil
end

-- Searching the catalog by hand (no request): every word must appear in the
-- title or author.
function AutoLink.search(catalog, query, limit)
    local words = {}
    for w in (norm(query) or ""):gmatch("%S+") do table.insert(words, w) end
    local results = {}
    if #words == 0 then return results end
    for _, entry in ipairs(catalog) do
        local hay = (norm(entry.title) or "") .. " " .. (norm(entry.author) or "")
        local all = true
        for _, w in ipairs(words) do
            if not hay:find(w, 1, true) then all = false break end
        end
        if all then
            table.insert(results, entry)
            if limit and #results >= limit then break end
        end
    end
    return results
end

-- Scanning -----------------------------------------------------------------------

local ok_ffi, ffiUtil = pcall(require, "ffi/util")
local realpath = ok_ffi and type(ffiUtil) == "table" and ffiUtil.realpath or nil
AutoLink.MAX_DEPTH = 20

-- Ebook files under dir, skipping hidden folders and KOReader's .sdr folders.
-- A folder reached twice (through a symlink) is walked once, so a link loop
-- can't make the scan run forever.
function AutoLink.listBooks(dir)
    local files = {}
    local visited = {}
    local function walk(path, depth)
        if #files >= AutoLink.MAX_FILES or depth > AutoLink.MAX_DEPTH then return end
        local real = realpath and realpath(path) or path
        if visited[real] then return end
        visited[real] = true
        local ok, iter, state = pcall(lfs.dir, path)
        if not ok then return end
        for name in iter, state do
            if name ~= "." and name ~= ".." and name:sub(1, 1) ~= "." then
                local full = (path == "/" and "" or path) .. "/" .. name
                local mode = lfs.attributes(full, "mode")
                if mode == "directory" then
                    if not name:match("%.sdr$") then walk(full, depth + 1) end
                elseif mode == "file" then
                    local ext = name:match("%.([^.]+)$")
                    if ext and AutoLink.EXTENSIONS[ext:lower()] then
                        table.insert(files, full)
                    end
                end
            end
        end
    end
    walk((dir:gsub("(.)/$", "%1")), 0)
    table.sort(files)
    return files
end

-- The whole catalog of ebook items, or nil if it can't be fetched.
function AutoLink.fetchCatalog()
    local libraries = AudiobookshelfApi:getLibraries()
    if not libraries then return nil end
    local catalog = {}
    for _, library in ipairs(libraries) do
        if library.mediaType == nil or library.mediaType == "book" then
            local items = AudiobookshelfApi:getLibraryItems(library.id)
            if not items then return nil end
            for _, item in ipairs(items) do
                table.insert(catalog, AutoLink.catalogEntry(item))
            end
        end
    end
    return catalog
end

-- Scans dir and sorts every unlinked book into matched / possible / none.
-- Returns nil, "catalog" if the catalog can't be fetched.
function AutoLink.scan(dir, on_progress)
    local catalog = AutoLink.fetchCatalog()
    if not catalog then return nil, "catalog" end
    local result = { catalog = catalog, matched = {}, possible = {}, none = {}, already = 0 }
    local files = AutoLink.listBooks(dir)
    for i, path in ipairs(files) do
        if on_progress then on_progress(i, #files) end
        -- getMapping also finds the link of a book that was moved here
        if BookMapping:getMapping(path, true) then
            result.already = result.already + 1
        else
            local info = AutoLink.localInfo(path)
            local status, found, reason = AutoLink.match(info, catalog)
            if status == "possible" then
                local confirmed = AutoLink.resolve(info, found)
                if confirmed then
                    status, found, reason = "match", confirmed, "file name or size"
                end
            end
            if status == "match" then
                table.insert(result.matched, { info = info, entry = found, reason = reason })
            elseif status == "possible" then
                table.insert(result.possible, { info = info, candidates = found })
            else
                table.insert(result.none, { info = info })
            end
        end
    end
    logger.dbg("AutoLink: scanned", #files, "files:", #result.matched, "matched,",
        #result.possible, "possible,", #result.none, "none")
    return result
end

function AutoLink.link(info, entry)
    BookMapping:setMapping(info.path, entry.id, nil, entry.title)
end

return AutoLink
