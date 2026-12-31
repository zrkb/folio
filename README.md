# Folio

Personal notes app for macOS: notebooks, tags, checklists, images, full-text search, and a Markdown editor
that hides its syntax while you read. SwiftUI + AppKit, no third-party dependencies, no account. Nothing leaves the Mac,
except what you ask Claude about.

Requires macOS 26 and Xcode 26 or later.

## Run

Open `Folio.xcodeproj` and press Run, or:

```sh
xcodebuild -project Folio.xcodeproj -scheme Folio -configuration Release -derivedDataPath build/release build
open build/release/Build/Products/Release/Folio.app
```

## Where the data lives

```
~/Library/Application Support/Folio/
├── library.sqlite   every note, notebook and tag, plus the search index
├── Attachments/     images and files, named by the SHA-256 of their content
└── Backups/         daily snapshots of library.sqlite, last 30 kept
```

- Note bodies are plain Markdown text in the `notes.body` column.
- Changes are saved 0.4 seconds after you stop typing, and when you switch notes, leave the app or quit.
- Images are referenced from the text as `![name](attachments/<file>)`. Attachments never change and are never
  deleted, so any snapshot works with the current `Attachments` folder.
- Imported notes keep their original Evernote content and metadata in `note_originals`.
- The database is not encrypted by the app. It relies on your user account and FileVault.

To restore a backup: quit Folio, delete `library.sqlite-wal` and `library.sqlite-shm`, and replace
`library.sqlite` with the snapshot you want.

Set `FOLIO_LIBRARY_PATH` to use another folder, for example while developing.

## Importing from Evernote

*File › Import Evernote Backup…* reads the `.db` file made by
[evernote-backup](https://github.com/vzhd1701/evernote-backup). The file is opened read-only and its login token is
never read. Importing the same backup again adds only new notes, and never overwrites a note you edited in Folio.

Text colors and fonts have no Markdown equivalent and are not shown.

## Writing

- Typing `[] ` starts a checkbox, and `#name` anywhere adds a tag.
- **Tables:** ⌥⌘T adds one, and pasting cells from a spreadsheet makes one. Tab and the arrows move between cells, Return
  goes to the row below, ⇧Return breaks a line, and Esc leaves the table. The *Table* menu has the rest.
- **Reading view** (⌘R) shows the note without symbols or accidental edits.
- **Copying** gives the text as you see it, without backticks or other symbols. Code blocks have a copy button, and
  ⇧⌘C copies the Markdown. Code copied on its own also loses the `$ ` that commands start with, ready for a terminal.
- **Undo** (⌘Z) covers typing and everything done to notes and notebooks: trash, delete, move, pin, duplicate, rename.

## Exporting

*File › Export…* (⇧⌘E) writes PDF, Word, HTML, Markdown or plain text, as one file or one file per note.
*Export All…* does it with the whole library, in one folder per notebook.

## Claude

⌥⌘J opens a panel under the note to ask about it, or about the selected text. The actions (summarize, translate, fix grammar…)
are also in the *Claude* menu and in the command list. ⇧⌘J puts the answer in the note, and ⌘Z takes it out.

- It needs your own API key from the [Claude Console](https://platform.claude.com/settings/keys), entered in
  *Settings › Claude* and kept in the login keychain. Usage is billed to that account, not to a Claude subscription.
- Only the note, or only the selected text, is sent, and only when you ask. Images and files are not.
- Conversations are kept in memory until you quit.

## Folio in Claude, ChatGPT and other apps

Folio speaks [MCP](https://modelcontextprotocol.io), so an agent can find, read, write and organize notes while you watch.
It is off at first. In *Settings › Claude*, choose what they can do under *Access to notes*, and then connect them there:

- **Claude** and **ChatGPT and Codex** have a *Connect* button. Restart them after it.
- **Claude Code** has a command to copy.
- Other apps can start `Folio.app/Contents/MacOS/Folio --mcp`.

| Access | What they can do |
| --- | --- |
| Read notes | Search, read, list the notebooks, read the open note, and show a note in the window |
| Read and add notes | Also create notes and notebooks, and add text at the end of a note |
| Read, add and edit notes | Also change passages, rename, move and pin |

- ⌘Z in Folio takes back what they did, one call at a time, until you quit. No note can be deleted this way.
- Notes tagged `#private`, or in the trash, stay hidden.
- Folio opens by itself, behind the other windows, when they change or show something.

## Settings

Fonts, spacing, accent color, light or dark mode, what the sidebar, note list and format bar show, what copying gives, and
every shortcut.

## Shortcuts

⌘O opens any note, notebook or tag by name, and ⇧⌘P lists every command with its shortcut. All but the ones in tables and
lists can be changed in *Settings › Shortcuts*.

| Keys | Action |
| --- | --- |
| ⌘N ⇧⌘N | New note, new checklist |
| ⌘O ⇧⌘P | Open quickly, commands |
| ⌘K ⌘F | Search all notes, find in note |
| ⌥⌘↑ ⌥⌘↓ | Previous or next note |
| ⌘[ ⌘] | Back, forward |
| ⌥⌘1 ⌥⌘2 ⌥⌘3 ⌥⌘4 | Notes, To-Do, Pinned, Trash |
| ⇧⌘M ⌥⌘P ⌘D ⇧⌘⌫ | Move to notebook, pin, duplicate, move to trash |
| ⇧⌘C ⇧⌘E ⌘P | Copy as Markdown, export, print |
| ⌘B ⌘I ⌘U ⌥⌘C ⇧⌘K | Bold, italic, underline, code, link |
| ⇧⌘X ⇧⌘H | Strikethrough, highlight |
| ⌘1 ⌘2 ⌘3 ⌘0 | Headings, body |
| ⇧⌘L ⇧⌘U | Checklist, mark as done |
| ⌘7 ⌘8 ⌘9 | Numbered list, bulleted list, quote |
| ⌥⌘T ⌥⌘E ⇧⌘A | Table, code block, attachment |
| ⌃⌘↑ ⌃⌘↓ | Move the line or the table row |
| Tab ⇧Tab | Change list level, or move between cells |
| ⌥⌘J ⇧⌘J | Ask Claude, put its answer in the note |
| ⌘R | Reading view |
| ⌃⌘S ⌃⌘L | Show or hide the sidebar, the note list |
| ⌘+ ⌘- | Bigger or smaller text |
