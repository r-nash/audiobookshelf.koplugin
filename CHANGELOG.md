## 0.3.0 (2026-12-13)

- Jump to audiobook position: moves the book to where you are in the audiobook, after asking. Matches the audiobook's chapter to the book's table of contents (by title or chapter number), and falls back to the percentage, marked as an estimate, when none matches. Warns when a matched chapter is far from the audiobook's percentage (audio tracks that aren't the book's chapters). Also available as a gesture
- Update book metadata: title, authors, series, language (as a language tag, for every language KOReader has hyphenation or typography rules for), keywords, description and optionally covers from Audiobookshelf, written as KOReader custom metadata. Shows the changes first, and keeps any field or cover you edited, reset or removed yourself
- Link books in a folder: scans a folder for unlinked books and matches them against the Audiobookshelf catalog by whole title and author (the server file's name or size breaks ties). You confirm the matches, or check them one by one, pick from possible matches, and can search for the rest
- Download several books at once: long-press a book or series to select books, a whole series or a whole list, then download them together. Existing files are never overwritten (same-named books get a numbered name), Wi-Fi is turned on first, and failed books stay selected for a retry
- Downloads go to a temporary file first, so a failed download no longer destroys an existing file or saves an error page as a book
- Book links follow a moved or renamed file, matched by KOReader's file fingerprint (copies are not linked, so unlinking stays unlinked)
- Sync uses only the ebook reading position, never the audiobook's listening position
- Automatic pushes (page turns, close, sleep) no longer overwrite a position written on another device: they check the server first and ask instead, and skip when your position hasn't moved
- On book open, on waking and when Wi-Fi connects, the plugin checks the server. When this device moved on and the server's ebook position is unchanged since this device last wrote or saw it, it pushes without asking; when the server's position changed elsewhere, it asks. The prompt offers "Use server", "Keep this device's position" and "Later"; dismissing it changes nothing
- A position that couldn't be sent at sleep (many devices turn Wi-Fi off first) is sent when Wi-Fi reconnects
- A position removed on the server ("Discard progress") isn't written back without asking. A book deleted on the server is reported as such, and automatic sync stops for it for the rest of the session
- "Keep this device's position" reads the server again first: if it moved while the prompt was open (e.g. overnight), you're asked again instead of overwriting it
- With "auto-pull on open" off, a conflict is still asked about when this device has a position to send, so it isn't left unsent
- "Pull progress now" offers to send this device's position when the server has none
- Positions count as in sync only within a page, not within 1% (a whole chapter in a long book), so a pull now moves you even when the server is only a few pages ahead
- A sync that fails right after waking no longer holds off the one when Wi-Fi connects
- Books linked with 0.2.1 or earlier have no sync history yet, so each may ask once which position to keep
- Listening to the audiobook never brings a sync prompt, since only the ebook position is compared
- Automatic and manual syncs need only Wi-Fi, not internet access, so a server on a home network works
- Downloading a non-main ebook file over a linked book removes that link instead of syncing to the wrong book
- Links follow a renamed folder, stay put while an SD card isn't inserted, and survive a book changing in place (e.g. Calibre re-sending it). A moved or changed book's sync history starts over, so a differing server position is asked about rather than pushed over
- Unlinking a book stays unlinked, even if an older link to the same file exists
- Search lists only books with an ebook (or a supplementary ebook file), and returns up to 500 results
- Fixed "%%" in sync messages, and the deprecated ButtonDialogTitle warning
- Fixed a crash when a book's details could not be loaded, and invalid server responses are treated as errors
- Refused connections count as network errors, and a missing server or token no longer pauses syncing for 10 minutes
- README reorganized: a feature list, a menu overview, setup from the gear icon in Browse library, and credits for the original plugin and its contributors
- Releases are versioned from audiobookshelf_version.lua, run the tests first, retry if an earlier publish failed, and only ship the plugin's own files

## 0.2.1 (2026-11-09)

- Read status in the browser: ● finished, ◐ started (reading or listening), ○ not started; series show how many books are read (ideas from paucapo's fork)
- Podcast libraries are hidden
- Progress sync uses KOReader's own reading percentage and jumps by percentage, which is more accurate for EPUBs
- In the file browser, the menu says to open a book instead of only greying out the sync items
- Removed the deprecated `name` field from _meta.lua
- Added tests (`sh tests/run.sh`, needs luajit), including a check that no `for _,` loop hides gettext

## 0.2.0 (2026-11-09, combined build)

- Back navigation: X, the Back key, swipe down and a back arrow step up one level (book page, search, series, library); the plugin only closes from the top level
- Progress sync from PR #16, with fixes: never sends isFinished = false (which reset finished books and audiobook positions), no network calls during page turns, automatic syncs only when online with a back-off after failures, push on sleep, manual actions turn Wi-Fi on
- Series grouping from PR #20, reworked: series listed alphabetically, books in numeric order, books in several series grouped under the first
- Book rows show "title by author" (PR #9)
- The plugin loads and opens its settings when audiobookshelf_config.lua is missing
- All settings share one store, so saving one setting can no longer overwrite another
- Settings changed in the plugin take effect immediately; trailing slashes in the server URL are ignored

## 0.1.3 (2025-12-01)

Merged a PR with a bunch of error handling (#12)

## 0.1.2 (2025-04-26)

Fix issue #6 where if a book has an unsafe character in the filename.  This sanitizes the name using util.getSafeFilename

## 0.1.1 (2025-04-25)

Add search functionality

Allow user to update settings from plugin

## 0.1.0 (2025-04-14)

First functionality to allow user to download books

## 0.0.1 (2025-04-10)

Initial release
