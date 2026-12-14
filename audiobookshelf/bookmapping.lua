local DataStorage = require("datastorage")
local LuaSettings = require("luasettings")
local logger = require("logger")
local util = require("util")

-- KOReader's fingerprint of a book file (the same one kosync uses), so a link
-- can follow the book when it is moved or renamed. nil if unavailable.
local function fileDigest(filepath)
    if type(util.partialMD5) ~= "function" then
        return nil
    end
    local ok, digest = pcall(util.partialMD5, filepath)
    if ok and type(digest) == "string" and digest ~= "" then
        return digest
    end
    return nil
end

local function fileSize(filepath)
    local f = io.open(filepath, "rb")
    if not f then return nil end
    local size = f:seek("end")
    f:close()
    return size
end

-- Below this, KOReader's fingerprint (1 KiB samples at fixed offsets) sees
-- little of a file: it is too weak to move a link by.
local MIN_FINGERPRINT_SIZE = 1024

-- Folders that hold mount points rather than books: when a book's nearest
-- existing folder is one of these, its storage is what's missing.
local MOUNT_PARENTS = { ["/"] = true, ["/mnt"] = true, ["/media"] = true, ["/storage"] = true,
    ["/run/media"] = true, ["/Volumes"] = true }

local function isMountParent(dir)
    return MOUNT_PARENTS[dir] or dir:match("^/media/[^/]+$") or dir:match("^/run/media/[^/]+$")
end

-- Whether the storage a missing file was on is itself missing, e.g. an SD
-- card that isn't inserted: then the book isn't gone, only out of reach,
-- and its link must not move to a copy elsewhere. Found from the nearest
-- folder of the path that still exists: an unmounted card leaves either no
-- folder (/storage/1234-ABCD on Android) or an empty mount point (/mnt/sd
-- on Kobo, /mnt/ext2 on PocketBook). An ordinary folder left empty by
-- moving its only book out is not a mount point.
local function storageMissing(filepath)
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    if not ok or type(lfs) ~= "table" or type(lfs.attributes) ~= "function" then return false end
    local dir = filepath:match("^(.*)/[^/]*$") or ""
    while dir ~= "" and lfs.attributes(dir, "mode") ~= "directory" do
        dir = dir:match("^(.*)/[^/]*$") or ""
    end
    if dir == "" then dir = "/" end
    if isMountParent(dir) then
        return true
    end
    local parent = dir:match("^(.*)/[^/]*$") or ""
    if parent == "" then parent = "/" end
    if isMountParent(parent) and type(lfs.dir) == "function" then
        local got, iter, state = pcall(lfs.dir, dir)
        if got then
            for name in iter, state do
                if name ~= "." and name ~= ".." then return false end
            end
            return true   -- an empty mount point
        end
    end
    return false
end

-- A link's state that belongs to one particular file: how far it was read
-- and synced, and which metadata and cover the plugin wrote into its
-- sidecar. Cleared when the link moves to a file that may not have it.
local function clearSyncState(mapping)
    mapping.server_percent = nil
    mapping.synced_percent = nil
    mapping.attempted_percent = nil
    mapping.own_props = nil
end

-- Whether the book's KOReader sidecar has a custom metadata file
-- ("findCustomMetadataFile") or custom cover ("findCustomCoverFile").
local function sidecarHas(fn, filepath)
    local DocSettings = package.loaded["docsettings"] or select(2, pcall(require, "docsettings"))
    return type(DocSettings) == "table" and type(DocSettings[fn]) == "function"
        and DocSettings[fn](DocSettings, filepath) and true or false
end

local function fileExists(filepath)
    local f = io.open(filepath, "rb")
    if f then
        f:close()
        return true
    end
    return false
end

local BookMapping = {
    -- Kept in KOReader's settings folder, not the plugin folder, so links
    -- survive reinstalling or replacing the plugin.
    mappings_file = DataStorage:getSettingsDir() .. "/audiobookshelf_mappings.lua",
    mappings = nil,
}
-- (for tests: folders under which mount points live)
BookMapping.MOUNT_PARENTS = MOUNT_PARENTS

function BookMapping:init()
    if self.mappings then
        return
    end
    self.mappings = LuaSettings:open(self.mappings_file)
end

-- Links are keyed by file path. When a path has no link, the file's
-- fingerprint is matched against links whose file no longer exists, so a
-- book that was moved or renamed (or its folder) keeps its link. A copy of
-- a linked book (the original still in place) is not linked, so unlinking
-- one copy stays unlinked. A link on storage that is missing (e.g. an SD
-- card that isn't mounted) is left alone.
--
-- refresh: also update the stored fingerprint when the file changed in
-- place (KOReader writing highlights into a PDF, Calibre re-sending a book
-- after a metadata edit, kepubify), so a later move is still recognised.
-- The link stays: a changed file at the same path is almost always the same
-- book. Its remembered sync state is dropped, though, so if it is another
-- book after all you're asked before anything is pushed. A different book
-- downloaded over it by this plugin gets its link replaced or removed at
-- download time. Used when a book is opened or scanned, not on every
-- lookup, since it reads part of the file.
--
-- A moved book's link keeps nothing of its old reading state either: the
-- book may open at another position (its KOReader sidecar may have stayed
-- behind), so the next sync asks rather than pushing.
function BookMapping:getMapping(filepath, refresh)
    self:init()
    local mappings = self.mappings:readSetting("mappings") or {}
    local mapping = mappings[filepath]
    if mapping then
        if not mapping.md5 then
            -- links made before fingerprints were stored get one now
            mapping.md5 = fileDigest(filepath)
            mapping.size = fileSize(filepath)
            if mapping.md5 then
                self:save(mappings)
            end
            return mapping
        end
        if refresh then
            local digest = fileDigest(filepath)
            if digest and digest ~= mapping.md5 then
                logger.dbg("BookMapping: file changed in place, new fingerprint for", filepath)
                mapping.md5 = digest
                mapping.size = fileSize(filepath)
                clearSyncState(mapping)
                self:save(mappings)
            end
        end
        return mapping
    end

    local size = fileSize(filepath)
    if not size or size < MIN_FINGERPRINT_SIZE then
        return nil
    end
    local digest = fileDigest(filepath)
    if not digest then
        return nil
    end
    -- only an unambiguous match moves: two missing links with this
    -- fingerprint (the same file linked twice) can't tell which is meant
    local found_path, found
    for old_path, candidate in pairs(mappings) do
        if candidate.md5 == digest and old_path ~= filepath
                and (candidate.size == nil or candidate.size == size)
                and not fileExists(old_path) then
            if found then return nil end
            found_path, found = old_path, candidate
        end
    end
    if not found or storageMissing(found_path) then
        return nil
    end
    mappings[found_path] = nil
    mappings[filepath] = found
    found.size = size
    clearSyncState(found)
    -- the plugin's metadata or cover may have stayed with the old sidecar
    if not sidecarHas("findCustomMetadataFile", filepath) then found.metadata_applied = nil end
    if not sidecarHas("findCustomCoverFile", filepath) then found.cover_applied = nil end
    self:save(mappings)
    logger.dbg("BookMapping: link for", found_path, "found again at", filepath)
    return found
end

function BookMapping:save(mappings)
    self.mappings:saveSetting("mappings", mappings)
    self.mappings:flush()
end

function BookMapping:setMapping(filepath, library_item_id, ebook_file_ino, title)
    self:init()
    local mappings = self.mappings:readSetting("mappings") or {}
    -- an earlier link at this path, or one unlinked before
    local unlinked = self.mappings:readSetting("unlinked_applied") or {}
    local old = mappings[filepath] or unlinked[filepath]
    if unlinked[filepath] then
        unlinked[filepath] = nil
        self.mappings:saveSetting("unlinked_applied", unlinked)
    end
    mappings[filepath] = {
        library_item_id = library_item_id,
        ebook_file_ino = ebook_file_ino,
        title = title,
        md5 = fileDigest(filepath),
        size = fileSize(filepath),
        linked_at = os.time(),
        last_sync = nil,
        -- what the plugin wrote into this file's sidecar stays the plugin's,
        -- so a later metadata update replaces it rather than keeping it as
        -- your own edit; if the sidecar no longer has it (the file was
        -- deleted and downloaded again), there's nothing to remember
        metadata_applied = old and sidecarHas("findCustomMetadataFile", filepath) and old.metadata_applied or nil,
        cover_applied = old and sidecarHas("findCustomCoverFile", filepath) and old.cover_applied or nil,
    }
    self.mappings:saveSetting("mappings", mappings)
    self.mappings:flush()
    logger.dbg("BookMapping: linked", filepath, "to", library_item_id)
end

-- A push the server confirmed: it now holds percent, and so does this device.
function BookMapping:recordPush(filepath, percent)
    self:init()
    local mappings = self.mappings:readSetting("mappings") or {}
    local m = mappings[filepath]
    if m then
        m.last_sync = os.time()
        m.server_percent = percent
        m.synced_percent = percent
        m.attempted_percent = nil
        m.server_last_update = nil
        self:save(mappings)
    end
end

-- server_percent: the ebook position the server held when this device last
-- wrote or saw it, or nil when unknown.
-- synced_percent: this device's position at that time, so an automatic
-- push can tell whether it moved since.
function BookMapping:setServerState(filepath, server_percent, synced_percent)
    self:init()
    local mappings = self.mappings:readSetting("mappings") or {}
    local m = mappings[filepath]
    if m and (m.server_percent ~= server_percent or m.synced_percent ~= synced_percent
            or m.attempted_percent ~= nil or m.server_last_update ~= nil) then
        m.server_percent = server_percent
        m.synced_percent = synced_percent
        m.attempted_percent = nil
        m.server_last_update = nil   -- kept by 0.3.0 test builds; no longer used
        self:save(mappings)
    end
end

-- A position this device is sending, before the server has confirmed it.
function BookMapping:setAttemptedPercent(filepath, percent)
    self:init()
    local mappings = self.mappings:readSetting("mappings") or {}
    local m = mappings[filepath]
    if m and m.attempted_percent ~= percent then
        m.attempted_percent = percent
        self:save(mappings)
    end
end

-- The metadata values the plugin last wrote for the book (see metadatasync).
function BookMapping:setMetadataApplied(filepath, applied)
    self:init()
    local mappings = self.mappings:readSetting("mappings") or {}
    if mappings[filepath] then
        mappings[filepath].metadata_applied = next(applied) ~= nil and applied or nil
        self:save(mappings)
    end
end

-- The book file's own metadata, as read when the plugin last opened it
-- (see metadatasync). Dropped when the file changes or the link moves.
function BookMapping:setOwnProps(filepath, props)
    self:init()
    local mappings = self.mappings:readSetting("mappings") or {}
    if mappings[filepath] then
        mappings[filepath].own_props = props
        self:save(mappings)
    end
end

-- Forget the plugin's record of writing these fields (keys = true).
function BookMapping:dropMetadataApplied(filepath, keys)
    if not keys then return end
    self:init()
    local mappings = self.mappings:readSetting("mappings") or {}
    local m = mappings[filepath]
    if m and m.metadata_applied then
        for key in pairs(keys) do m.metadata_applied[key] = nil end
        if next(m.metadata_applied) == nil then m.metadata_applied = nil end
        self:save(mappings)
    end
end

-- A fingerprint of the custom cover the plugin set (see metadatasync), or nil.
function BookMapping:setCoverApplied(filepath, fingerprint)
    self:init()
    local mappings = self.mappings:readSetting("mappings") or {}
    if mappings[filepath] then
        mappings[filepath].cover_applied = fingerprint
        self:save(mappings)
    end
end

-- Also drops links to missing files with the same fingerprint (the same
-- book linked before at a path that's gone), which would otherwise move
-- onto this file the next time it's opened and undo the unlinking.
function BookMapping:removeMapping(filepath)
    self:init()
    local mappings = self.mappings:readSetting("mappings") or {}
    if mappings[filepath] then
        local md5 = mappings[filepath].md5
        if md5 then
            for other, m in pairs(mappings) do
                if other ~= filepath and m.md5 == md5 and not fileExists(other)
                        and not storageMissing(other) then
                    mappings[other] = nil
                end
            end
        end
        -- what the plugin wrote into the sidecar stays the plugin's if the
        -- book is linked again later
        local was = mappings[filepath]
        if was.metadata_applied or was.cover_applied then
            local unlinked = self.mappings:readSetting("unlinked_applied") or {}
            unlinked[filepath] = { metadata_applied = was.metadata_applied, cover_applied = was.cover_applied }
            self.mappings:saveSetting("unlinked_applied", unlinked)
        end
        mappings[filepath] = nil
        self.mappings:saveSetting("mappings", mappings)
        self.mappings:flush()
        logger.dbg("BookMapping: unlinked", filepath)
        return true
    end
    return false
end

-- After a download through the plugin saved a file at filepath: the
-- book's main ebook file is linked to its item (replacing any link there);
-- any other file saved over a linked book loses that link, since it is no
-- longer that book.
function BookMapping:linkDownload(filepath, is_primary, library_item_id, ebook_file_ino, title)
    if is_primary then
        self:setMapping(filepath, library_item_id, ebook_file_ino, title)
    else
        self:removeMapping(filepath)
    end
end

function BookMapping:getAllMappings()
    self:init()
    return self.mappings:readSetting("mappings") or {}
end

return BookMapping
