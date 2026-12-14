-- Updates linked books' metadata from Audiobookshelf, the same way KOReader's
-- Book information > edit does: as custom metadata in the book's sidecar
-- folder (custom_metadata.lua, and cover.jpg for the cover). The book files
-- are never changed, and any field can be reset in Book information.
--
-- Your own edits win: the link records each value the plugin wrote, and a
-- field is only replaced if it is not customized, or still holds the value
-- the plugin wrote last time.
local AudiobookshelfApi = require("audiobookshelf/audiobookshelfapi")
local BookMapping = require("audiobookshelf/bookmapping")
local DocSettings = require("docsettings")
local logger = require("logger")

local MetadataSync = {
    -- the fields KOReader lets you customize (FileManagerBookInfo.props)
    PROPS = { "title", "authors", "series", "series_index", "language", "keywords", "description" },
}

-- KOReader uses a book's language to choose hyphenation and typography
-- rules, and expects a language tag ("en", "fr", "pt-BR"). Audiobookshelf's
-- language is free text, often a name ("English"). Names of common languages
-- are turned into tags; anything else that isn't a tag is not written.
local LANGUAGE_TAGS = {
    english = "en", french = "fr", ["français"] = "fr", francais = "fr", german = "de", deutsch = "de",
    spanish = "es", ["español"] = "es", espanol = "es", italian = "it", italiano = "it",
    portuguese = "pt", ["português"] = "pt", portugues = "pt", dutch = "nl", nederlands = "nl",
    russian = "ru", polish = "pl", polski = "pl", swedish = "sv", svenska = "sv",
    norwegian = "no", norsk = "no", danish = "da", dansk = "da", finnish = "fi", suomi = "fi",
    czech = "cs", slovak = "sk", hungarian = "hu", romanian = "ro", greek = "el", turkish = "tr",
    ukrainian = "uk", bulgarian = "bg", croatian = "hr", serbian = "sr", slovenian = "sl",
    catalan = "ca", basque = "eu", galician = "gl", irish = "ga", welsh = "cy", icelandic = "is",
    estonian = "et", latvian = "lv", lithuanian = "lt", hebrew = "he", arabic = "ar", persian = "fa",
    hindi = "hi", bengali = "bn", japanese = "ja", korean = "ko", chinese = "zh", vietnamese = "vi",
    thai = "th", indonesian = "id", malay = "ms", latin = "la", esperanto = "eo",
    -- the rest of the languages KOReader has hyphenation or typography rules for
    armenian = "hy", assamese = "as", georgian = "ka", gujarati = "gu", kannada = "kn",
    macedonian = "mk", malayalam = "ml", marathi = "mr", nepali = "ne", occitan = "oc",
    odia = "or", oriya = "or", punjabi = "pa", romansh = "rm", sanskrit = "sa", tamil = "ta",
    telugu = "te", zulu = "zu", friulian = "fur", piedmontese = "pms",
}

-- Language codes as KOReader's hyphenation finds them: the two-letter codes
-- above, with the three-letter codes of the same languages (ISO 639-2, both
-- forms) turned into them. Norwegian Bokmål and Nynorsk use "no".
local TWO_LETTER = {}
for _name, code in pairs(LANGUAGE_TAGS) do TWO_LETTER[code] = code end
for pair in ([[eng=en fre=fr fra=fr ger=de deu=de spa=es ita=it por=pt dut=nl nld=nl rus=ru
    pol=pl swe=sv nor=no nob=no nno=no nb=no nn=no dan=da fin=fi cze=cs ces=cs slo=sk slk=sk
    hun=hu rum=ro ron=ro gre=el ell=el tur=tr ukr=uk bul=bg hrv=hr srp=sr slv=sl cat=ca
    baq=eu eus=eu glg=gl gle=ga wel=cy cym=cy ice=is isl=is est=et lav=lv lit=lt heb=he
    ara=ar per=fa fas=fa hin=hi ben=bn jpn=ja kor=ko chi=zh zho=zh vie=vi tha=th ind=id
    may=ms msa=ms lat=la epo=eo arm=hy hye=hy hyw=hy asm=as guj=gu kan=kn mac=mk mkd=mk
    mal=ml mar=mr nep=ne oci=oc ori=or pan=pa pnb=pa roh=rm san=sa tam=ta tel=te zul=zu geo=ka kat=ka]]):gmatch("%S+") do
    local from, to = pair:match("^(%a+)=(%a+)$")
    TWO_LETTER[from] = to
end

-- The language's two-letter code, or nil if it isn't a known code.
local function primaryCode(tag)
    local primary = type(tag) == "string" and tag:match("^(%a+)")
    return primary and TWO_LETTER[primary:lower()]
end

function MetadataSync.languageTag(language)
    if type(language) ~= "string" then return nil end
    local s = language:gsub("^%s+", ""):gsub("%s+$", "")
    if s == "" then return nil end
    -- already a code, optional subtags ("en", "eng", "pt-BR", "zh_Hant"),
    -- written in lower case as codes are; capitalized words ("No", "May",
    -- "Old") are not codes. Returned as KOReader resolves it: two letters,
    -- "-" between subtags ("deu" gives "de", "pt_BR" gives "pt-BR").
    local primary, rest = s:match("^(%l%l%l?)$"), ""
    if not primary then primary, rest = s:match("^(%l%l%l?)([-_][%w%-_]+)$") end
    if primary then
        local code = TWO_LETTER[primary]
        if not code then return nil end
        return code .. rest:gsub("_", "-")
    end
    -- lower() only knows ASCII: "FRANÇAIS" needs its accented capitals too
    local lowered = s:lower():gsub("\195([\128-\158])", function(c)
        return "\195" .. string.char(c:byte() + 32)
    end)
    return LANGUAGE_TAGS[lowered]
end

-- "en", "eng" and "en-US" are the same language for this purpose: if the
-- book's own tag already names the language, it is kept as it is.
local function sameLanguage(a, b)
    if not a or not b then return false end
    local pa, pb = primaryCode(a), primaryCode(b)
    if pa and pb then return pa == pb end
    return (a:match("^(%a+)") or a):lower() == (b:match("^(%a+)") or b):lower()
end

local function fileExists(path)
    local f = io.open(path, "rb")
    if f then f:close() return true end
    return false
end

local function nonEmpty(s)
    if type(s) == "string" and s:match("%S") then return s end
    return nil
end

-- KOReader's metadata fields from an expanded Audiobookshelf item. A field
-- Audiobookshelf has no value for is nil.
function MetadataSync.propsFromItem(item)
    local metadata = item and item.media and item.media.metadata or {}
    local props = {}
    props.title = nonEmpty(metadata.title)

    local authors = {}
    for _, author in ipairs(type(metadata.authors) == "table" and metadata.authors or {}) do
        if nonEmpty(author.name) then table.insert(authors, author.name) end
    end
    if #authors == 0 and nonEmpty(metadata.authorName) then
        for name in metadata.authorName:gmatch("[^,]+") do
            name = name:gsub("^%s+", ""):gsub("%s+$", "")
            if name ~= "" then table.insert(authors, name) end
        end
    end
    -- KOReader keeps several authors one per line
    if #authors > 0 then props.authors = table.concat(authors, "\n") end

    -- the first series, as in the browser
    local series = type(metadata.series) == "table" and metadata.series[1]
    if series and nonEmpty(series.name) then
        props.series = series.name
        props.series_index = tonumber(series.sequence)
    elseif nonEmpty(metadata.seriesName) then
        local name, seq = metadata.seriesName:match("^(.-) #([%d%.]+)")
        props.series = name and name ~= "" and name or metadata.seriesName:match("^([^,]+)")
        props.series_index = tonumber(seq)
    end

    props.language = MetadataSync.languageTag(metadata.language)

    local keywords = {}
    for _, list in ipairs({ metadata.genres, item and item.media and item.media.tags }) do
        for _, word in ipairs(type(list) == "table" and list or {}) do
            if nonEmpty(word) then table.insert(keywords, word) end
        end
    end
    if #keywords > 0 then props.keywords = table.concat(keywords, "\n") end

    props.description = nonEmpty(metadata.description)
    return props
end

-- The book's own metadata (from the file), as KOReader knows it. Opening
-- the document is allowed only when writing, where a correct copy matters:
-- KOReader restores from it when you reset a customized field.
local function originalProps(path, allow_open)
    local ok, BookInfo = pcall(require, "apps/filemanager/filemanagerbookinfo")
    if not ok or type(BookInfo) ~= "table" or type(BookInfo.getDocProps) ~= "function" then
        return nil
    end
    local custom_file = DocSettings:findCustomMetadataFile(path)
    if custom_file then
        -- getDocProps would merge in the custom values; the stored copy of
        -- the original is what we want
        return DocSettings.openSettingsFile(custom_file):readSetting("doc_props")
    end
    if not allow_open then
        -- read when the plugin last opened this book to apply metadata, for
        -- a book KOReader itself never opened (it knows nothing about it
        -- without opening it, which is slow)
        local mapping = BookMapping:getMapping(path)
        if mapping and type(mapping.own_props) == "table" then
            return mapping.own_props
        end
    end
    local got, props = pcall(BookInfo.getDocProps, { ui = {} }, path, nil, not allow_open)
    if not (got and type(props) == "table") then
        -- older KOReader versions, or getDocProps failing: the book's own
        -- sidecar keeps a copy of its metadata once it has been opened
        local has = pcall(function()
            if DocSettings.hasSidecarFile and DocSettings:hasSidecarFile(path) then
                props = DocSettings:open(path):readSetting("doc_props")
            end
        end)
        if not has or type(props) ~= "table" then return nil end
    end
    local copy = {}
    for _, key in ipairs(MetadataSync.PROPS) do copy[key] = props[key] end
    copy.pages = props.pages
    return copy
end

local function customProps(path)
    local custom_file = DocSettings:findCustomMetadataFile(path)
    if not custom_file then return {}, nil end
    local settings = DocSettings.openSettingsFile(custom_file)
    return settings:readSetting("custom_props") or {}, custom_file
end

-- Works out the changes for one linked book, without writing anything.
-- Returns { path, item_id, title, changes = { key = { from, to } }, kept = { key, ... } }
-- or nil, reason ("missing" | "fetch_failed").
function MetadataSync.planBook(path, mapping)
    if not fileExists(path) then return nil, "missing" end
    -- the stored link (refreshing its fingerprint if the file changed)
    mapping = BookMapping:getMapping(path, true) or mapping
    local item = AudiobookshelfApi:getLibraryItem(mapping.library_item_id)
    if not item then return nil, "fetch_failed" end

    local wanted = MetadataSync.propsFromItem(item)
    local custom = customProps(path)
    local applied = mapping.metadata_applied or {}
    local original = originalProps(path, false) or {}

    local plan = {
        path = path,
        item_id = mapping.library_item_id,
        title = wanted.title or mapping.title,
        changes = {},
        kept = {},
        has_cover = item.media ~= nil and item.media.coverPath ~= nil and item.media.coverPath ~= "",
    }
    for _, key in ipairs(MetadataSync.PROPS) do
        local current_custom = custom[key]
        local ours = current_custom ~= nil and current_custom == applied[key]
        local new = wanted[key]
        if key == "language" and new and sameLanguage(new, current_custom or original[key]) then
            new = current_custom or original[key]
        end
        if current_custom ~= nil and not ours then
            -- customized by you: keep it, and say so if the server differs
            if new ~= nil and new ~= current_custom then
                table.insert(plan.kept, key)
            end
        elseif current_custom == nil and applied[key] ~= nil and new == applied[key] then
            -- the plugin set this before and you reset it in Book information:
            -- keep your reset until Audiobookshelf has a different value
            if new ~= original[key] then
                table.insert(plan.kept, key)
            end
        else
            -- not customized, or holding the plugin's own value: the custom
            -- value should be the server's, or none at all when the server
            -- has nothing or agrees with the book's own metadata
            local target = new
            if new == nil or new == original[key] then target = nil end
            if target ~= current_custom then
                local effective = current_custom
                if effective == nil then effective = original[key] end
                plan.changes[key] = { from = effective, to = target }
            end
        end
    end
    return plan
end

function MetadataSync.hasChanges(plan)
    return next(plan.changes) ~= nil
end

-- Writes one book's changes. A field with to = nil is reset to the book's
-- own value. Returns true on success, and "unchanged" as a second value when
-- it turned out there was nothing to write.
function MetadataSync.applyBook(plan, ui)
    local custom_file = DocSettings:findCustomMetadataFile(plan.path)
    local settings
    local applied_drop
    if custom_file then
        settings = DocSettings.openSettingsFile(custom_file)
    else
        settings = DocSettings.openSettingsFile()
        -- like KOReader, keep a copy of the original metadata to reset to
        local original = originalProps(plan.path, true) or {}
        settings:saveSetting("doc_props", original)

        -- The plan was made without opening the book (slow), so for a book
        -- KOReader hasn't opened yet it may not have known the book's own
        -- values. A server value the book already has needs no override.
        for key, change in pairs(plan.changes) do
            local own = original[key]
            if change.to ~= nil and own ~= nil
                    and (change.to == own or (key == "language" and sameLanguage(change.to, own))) then
                plan.changes[key] = nil
                applied_drop = applied_drop or {}
                applied_drop[key] = true
            end
        end
    end
    if next(plan.changes) == nil then
        BookMapping:dropMetadataApplied(plan.path, applied_drop)
        -- nothing is written, so no custom file keeps the book's own values:
        -- remember them, so the next plan needn't open the book again
        local own = settings:readSetting("doc_props")
        if own and next(own) ~= nil then BookMapping:setOwnProps(plan.path, own) end
        return true, "unchanged"
    end
    local custom = settings:readSetting("custom_props") or {}
    local mapping = BookMapping:getMapping(plan.path)
    local applied = mapping and mapping.metadata_applied or {}
    for key in pairs(applied_drop or {}) do applied[key] = nil end
    for key, change in pairs(plan.changes) do
        custom[key] = change.to
        applied[key] = change.to
    end
    settings:saveSetting("custom_props", custom)

    local ok = true
    if next(custom) == nil then
        if custom_file then
            os.remove(custom_file)
            DocSettings.removeSidecarDir(custom_file:match("^(.*)/[^/]+$"))
        end
    else
        ok = settings:flushCustomMetadata(plan.path) and true or false
    end
    if not ok then
        logger.warn("MetadataSync: cannot write custom metadata for", plan.path)
        return false
    end
    BookMapping:setMetadataApplied(plan.path, applied)

    -- the open book shows the new values at once
    if ui and ui.document and ui.document.file == plan.path then
        if ui.doc_props then
            for key, change in pairs(plan.changes) do
                local value = change.to
                if value == nil then
                    local original = settings:readSetting("doc_props") or {}
                    value = original[key]
                end
                ui.doc_props[key] = value
            end
            if plan.changes.title then
                -- like KOReader: with no title, the file name is shown
                ui.doc_props.display_title = ui.doc_props.title
                    or plan.path:match("([^/]+)$"):gsub("%.[^.]+$", "")
            end
        end
        if ui.doc_settings and ui.doc_settings.getCustomMetadataFile then
            ui.doc_settings:getCustomMetadataFile(true)
        end
    end
    return true
end

-- A fingerprint of a cover file, to recognise the one the plugin set.
local function coverPrint(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local size = f:seek("end")
    f:seek("set", 0)
    local head = f:read(4096) or ""
    f:close()
    local sum = 0
    for i = 1, #head, 7 do sum = (sum * 31 + head:byte(i)) % 2147483647 end
    return size .. ":" .. sum
end

-- Sets the Audiobookshelf cover as the book's custom cover, unless you chose
-- otherwise. Returns:
--   "updated"   set or replaced (only the plugin's own earlier cover is replaced)
--   "kept"      a cover you set yourself is there, or you removed the
--               plugin's cover in Book information
--   "no_cover"  the book has no cover on Audiobookshelf
--   "failed"    download or copy failed
function MetadataSync.applyCover(plan, tmp_dir, ui)
    if not plan.has_cover then return "no_cover" end
    local mapping = BookMapping:getMapping(plan.path) or {}
    local applied = mapping.cover_applied
    local existing = DocSettings:findCustomCoverFile(plan.path)
    if existing then
        if type(applied) ~= "string" or coverPrint(existing) ~= applied then
            return "kept"   -- not the cover the plugin set
        end
    elseif applied then
        return "kept"       -- the plugin's cover was removed: leave it removed
    end
    local tmp = tmp_dir .. "/abs_cover_" .. tostring(plan.item_id):gsub("[^%w%-_]", "_") .. ".jpg"
    if not AudiobookshelfApi:downloadCover(plan.item_id, tmp) then
        return "failed"
    end
    if existing then os.remove(existing) end
    local ok = DocSettings:flushCustomCover(plan.path, tmp)
    os.remove(tmp)
    if not ok then return "failed" end
    local written = DocSettings:findCustomCoverFile(plan.path)
    BookMapping:setCoverApplied(plan.path, written and coverPrint(written) or nil)
    if ui and ui.document and ui.document.file == plan.path and ui.doc_settings
            and ui.doc_settings.getCustomCoverFile then
        ui.doc_settings:getCustomCoverFile(true)
    end
    return "updated"
end

-- Plans every linked book. on_progress(i, n) before each.
-- Returns { plans = { plan with changes, ... }, unchanged = n, missing = n,
-- failed = n, kept = n (fields you edited, left alone) }.
function MetadataSync.planAll(on_progress)
    local mappings = BookMapping:getAllMappings()
    local paths = {}
    for path in pairs(mappings) do table.insert(paths, path) end
    table.sort(paths)
    local result = { plans = {}, all = {}, unchanged = 0, missing = 0, failed = 0, kept = 0 }
    for i, path in ipairs(paths) do
        if on_progress then on_progress(i, #paths) end
        local plan, reason = MetadataSync.planBook(path, mappings[path])
        if not plan then
            if reason == "missing" then
                result.missing = result.missing + 1
            else
                result.failed = result.failed + 1
            end
        else
            table.insert(result.all, plan)
            result.kept = result.kept + #plan.kept
            if MetadataSync.hasChanges(plan) then
                table.insert(result.plans, plan)
            else
                result.unchanged = result.unchanged + 1
            end
        end
    end
    return result
end

return MetadataSync
