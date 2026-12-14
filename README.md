# Audiobookshelf for KOReader

A KOReader plugin to browse and download books from an [Audiobookshelf](https://www.audiobookshelf.org/) server and sync your reading progress with it.

This is a fork of [naleo/audiobookshelf.koplugin](https://github.com/naleo/audiobookshelf.koplugin), the original plugin by naleo. It builds on that work and merges contributions from other forks (see [Credits](#credits)).

## Features

- Browse your libraries by book or series, see read status, and search
- Download one book or many at once
- Sync your ebook reading position in both directions, without overwriting a position written on another device
- Jump to where you are in the audiobook, after confirming
- Link books already on your device, one at a time or a whole folder at once
- Update book metadata (title, authors, series, language, keywords, description, cover) from Audiobookshelf

## Installation

1. Unzip the [latest release](../../releases/latest) into your KOReader `plugins` folder, so you get `plugins/audiobookshelf.koplugin/`.
2. Restart KOReader.
3. Open Tools > Audiobookshelf > Browse library and tap the gear icon at the top left. Enter your server URL and your API key. The API key is on your Audiobookshelf server, at Settings > Users > your username.

Instead of step 3, you can copy `audiobookshelf_config.example.lua` to `audiobookshelf_config.lua` and fill in `server` and `token`. That file holds your API key, so don't share it.

## Menu

Everything is in Tools > Audiobookshelf:

| Item | What it does |
| --- | --- |
| Browse library | Browse and download books |
| Link books in a folder… | Match books already on your device to Audiobookshelf |
| Update book metadata… | Update linked books' metadata from Audiobookshelf |
| Push progress now | Send this book's position to the server |
| Pull progress now | Move to the server's position for this book |
| Jump to audiobook position | Move to where you are in the audiobook |
| Linked: … / Not linked to Audiobookshelf | Unlink this book, or link it by searching |
| Sync settings | Automatic sync options |

Push, pull and the audiobook jump can also be assigned to a gesture in KOReader's gesture settings. Push and pull are under General, and the jump is under Reader.

![FileManager_2025-04-14_164132](https://github.com/user-attachments/assets/99ccfb5c-67b7-47a9-bdd0-cca2ece99c4e)

## Browsing and downloading

Select "Browse library" to see the libraries available to your Audiobookshelf user. Podcast libraries are hidden.

![FileManager_2025-04-14_171731](https://github.com/user-attachments/assets/09d924c7-96d1-41d1-b68e-614da964cd63)

Open a library to see its books and series. Only items with at least one ebook file are listed. Books show ● finished, ◐ started or ○ not started, and series show how many of their books are read.

![FileManager_2025-04-14_171903](https://github.com/user-attachments/assets/423a5c74-2578-4361-bc5a-acdfc3286ddf)

Tap a book to open its details page, which lists its downloadable files:

![FileManager_2025-04-14_172035](https://github.com/user-attachments/assets/43c94cb7-28d1-4931-a658-8e321c528ea9)

Tap a file and pick a folder to download it.

![FileManager_2025-04-14_172211](https://github.com/user-attachments/assets/a05ce960-48ae-4bf7-a5a3-54b161a3b211)

X, the Back key, swiping down and the back arrow each go up one level (book, search, series, library). On devices with a D-pad, you can download with the keys alone.

### Downloading several books at once

1. Long-press a book or a series in any list to open the selection menu.
2. Select that book, a whole series, or every book in the list. While anything is selected, tapping a book selects or unselects it (✓). Tapping a series still opens it, so you can pick books from several lists.
3. Long-press again, choose "Download N selected", and pick the folder.

Each book's main ebook file is downloaded and linked for progress sync. Existing files are never overwritten:

- A book already downloaded to that folder is skipped.
- A different book with the same filename is saved as "name (2).ext".
- An unlinked file with the same name is left alone and listed in the summary.

Books that fail stay selected, so you can retry them.

## Progress sync

The plugin syncs your ebook reading position with Audiobookshelf. Only the ebook position is synced. The audiobook listening position is never used as a page position, because the two don't line up. To move to your audiobook position on purpose, use [Jump to audiobook position](#jump-to-audiobook-position).

### Linking books

A book syncs once it is linked to its Audiobookshelf entry.

- **Downloaded books** are linked automatically. Only a book's main ebook file is linked, because Audiobookshelf keeps one reading position per book.
- **A single book:** open it, go to Tools > Audiobookshelf > "Not linked to Audiobookshelf", search for the book and select it.
- **A whole folder:** see [Linking a folder](#linking-a-folder).

Links are stored in KOReader's `settings/audiobookshelf_mappings.lua`, so they survive reinstalling the plugin.

A link follows the book when you move or rename the file or its folder, because the plugin recognizes it by KOReader's file fingerprint. A copy of a linked book is not linked while the original is still in place. Links of books on an SD card stay put while the card isn't inserted. A book that changes in place (for example Calibre sending it again after a metadata edit) keeps its link.

A moved or changed book's sync state starts over, so it may open at another position. If the server's position differs, the next sync asks rather than pushing over it. Downloading a different file over a linked book through the plugin replaces or removes that link.

### When it syncs

- **Closing a book and going to sleep** push your position. Many devices (Kobo, for one) turn Wi-Fi off before sleeping. Then the position is sent the next time Wi-Fi connects.
- **Page turns** push your position after a set number of turns (5 by default), once you stay on a page for about 10 seconds.
- **Opening a book, waking and Wi-Fi connecting** check the server's position:
  - If the server still has the position this device last wrote or saw, and you've read further here (for example offline), your position is pushed without asking.
  - If the server's position changed elsewhere, or the book was only just linked, you're asked which to keep. This happens when "Auto-pull on book open" is on, or when this device has a position waiting to be sent.
- **Push progress now / Pull progress now** sync on demand, and turn Wi-Fi on if needed. Pull offers to move in either direction, or to send this device's position when the server has none.

Automatic syncs only run when Wi-Fi is already connected; they never turn Wi-Fi on. A server on a home network without internet access works. If the server can't be reached, automatic syncs pause for 10 minutes. A failure just before Wi-Fi connects (for example right after waking) doesn't hold off the check when it does connect.

### When positions differ

Automatic pushes never overwrite a position written elsewhere. Before pushing, the plugin checks that the server's position is still the one this device last wrote or saw. If you read on another device meanwhile, it asks instead, with three choices:

- **Use server** moves to the server's position.
- **Keep this device's position** sends yours. If the server moved again while the prompt was open, you're asked again instead.
- **Later** (or dismissing the prompt) changes nothing, and doesn't ask about that position again until you next open the book.

Positions within a page of each other count as in sync. Nothing is pushed when your position hasn't moved since the last sync. Positions are compared, not clocks, so a wrong device clock can't cause an overwrite. Listening to the audiobook doesn't change the ebook position, so it never brings a prompt.

If the server no longer has a position this device synced before ("Discard progress" in Audiobookshelf), you're asked before it is written again. "Later" asks again the next time you open the book.

If the book was deleted on the server, automatic sync stops for it for the rest of the session, or until you link it again. The plugin tells you when it would otherwise have asked, or when you push or pull with a position to send.

Reaching the end of a book marks it finished on the server. The plugin never marks a book unfinished, so it can't reset a finished book or its audiobook position.

### Jump to audiobook position

"Jump to audiobook position" moves the book to where you are in its audiobook. It always asks first, and shows the audiobook chapter, the matching chapter in the book and both pages.

- The audiobook's current chapter is matched to the book's table of contents by title or chapter number, and your position within the chapter is carried over.
- If no chapter matches, the page is estimated from the audiobook's percentage, and the prompt says so.
- If a matched chapter is far from where the audiobook's percentage points, the prompt warns you. This happens when the audiobook's chapters are audio tracks rather than the book's chapters.

It only moves this device. The new position is then pushed as usual.

### Sync settings

Tools > Audiobookshelf > Sync settings:

- **Auto-push on book close** (on/off)
- **Auto-push on page turns** (on/off)
- **Pages before sync** (1–50)
- **Auto-pull on book open** (on/off). When off, you're still asked when the server changed and this device has a position to send, since an automatic push would otherwise never send it.

You can also set these in `audiobookshelf_config.lua`:

```lua
["sync"] = {
    ["auto_push_on_close"] = true,
    ["auto_push_on_page_turn"] = true,
    ["page_threshold"] = 5,
    ["auto_pull_on_open"] = true,
}
```

## Linking a folder

For books already on your device (copied over USB, sent from Calibre, or downloaded with an older version), go to Tools > Audiobookshelf > "Link books in a folder…" and pick a folder. Its subfolders are included. The plugin fetches the Audiobookshelf catalog once and sorts each unlinked book into one of three groups:

- **Found:** the whole title and an author's surname agree. These come from what KOReader knows about the book, or from a filename like "Author - Title.epub". When several books share the title, the one whose ebook file on the server has the same name or size as yours is chosen. You see the list of file and book before anything is linked, and can check them one by one to leave out a wrong one.
- **Possible match:** the title matches but nothing confirms it, or only the part before a subtitle matches. So "Mistborn: The Final Empire" is never linked to "Mistborn: The Well of Ascension" without you choosing it. You're shown the candidates and can pick one, search, or skip.
- **No match:** you can search the catalog by title or author words, or skip.

Nothing is linked without you seeing it first, because a wrong link would sync progress to the wrong book. Books already linked are left alone.

## Updating metadata

Tools > Audiobookshelf > "Update book metadata…" checks every linked book against Audiobookshelf and shows a summary before changing anything. You can list the changes, update the metadata, or update the metadata and covers.

- **Fields:** title, authors, series and series number, language, keywords (genres and tags) and description. KOReader has no fields for publisher or year.
- **Language** is written as a language tag ("en", "fr", "pt-BR"), since KOReader picks hyphenation from it. Language names ("French") and three-letter codes ("fre", "deu") are turned into tags for every language KOReader has rules for. Other text is left out, and a book whose own tag already names the language keeps it.
- **Where it's written:** the same place as editing the book in KOReader's Book information, as custom metadata in the book's sidecar folder. The book file itself is never changed, and any field can be reset in Book information.
- **Your edits win.** A field you edited in KOReader is kept, and so is a cover you set yourself. Only values the plugin wrote earlier, or fields you never customized, are updated. If you reset a field the plugin wrote, or remove its cover, it stays that way. A reset field is only updated again once Audiobookshelf has a new value for it.
- If Audiobookshelf later has no value for a field, or the same value as the book file, the plugin's override is removed.
- Only linked books are updated, so link your books first.

This needs KOReader 2023.04 or later, which added editable book metadata.

## Development

`sh tests/run.sh` runs the plugin's real code against stand-ins for KOReader (needs `luajit`). It starts from a copy with no config file. It covers navigation, series grouping, read status, progress sync, links that follow moved books, downloading several books, linking a folder, updating metadata and the audiobook jump.

GitHub Actions runs the tests on every push and pull request. To release, bump `audiobookshelf_version.lua` and add a matching `## <version>` section to `CHANGELOG.md`. The next push to master then tags `v<version>` and publishes the zip, using that section as the release notes.

## Credits

- [naleo](https://github.com/naleo) wrote the [original plugin](https://github.com/naleo/audiobookshelf.koplugin): library browsing, search, downloading and settings.
- Contributions merged from the original repo's pull requests and forks:
  - Joshua Frederick: bidirectional progress sync ([#16](https://github.com/naleo/audiobookshelf.koplugin/pull/16))
  - Pau Capó: series ([#20](https://github.com/naleo/audiobookshelf.koplugin/pull/20)), and ideas for the read status
  - Dominic Doty: "title by author" book rows ([#9](https://github.com/naleo/audiobookshelf.koplugin/pull/9))
  - VeryFunnyMonkey: error handling ([#12](https://github.com/naleo/audiobookshelf.koplugin/pull/12))
  - Rémi Saurel: Wi-Fi prompt ([#24](https://github.com/naleo/audiobookshelf.koplugin/pull/24))
  - Brandon Stout: D-pad and physical-key navigation ([#33](https://github.com/naleo/audiobookshelf.koplugin/pull/33))
  - Jan Schäferling: config path lookup ([#18](https://github.com/naleo/audiobookshelf.koplugin/pull/18))

Released under the MIT License (see [LICENSE](LICENSE)).
