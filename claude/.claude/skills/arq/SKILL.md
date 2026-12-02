---
name: arq
description: >-
  Look up what the Arq 7 backups hold through the `arq` script, which reads Arq's local
  backup index: the versions of a file and when each appeared, where a file with a given
  name was, what a folder held in an earlier backup, which backups exist. Use for ANY
  question about backups, older versions, or recovering a deleted or overwritten file — e.g.
  "what versions of foo.txt do we have", "when did this file change", "I deleted X, can we
  get it back", "what was in this folder last week", "when was the last backup".
---

# Arq 7 backups (`arq`)

Arq has no API or CLI for browsing backups (`arqc` only manages plans and licenses). The
agent keeps an index of every backup in a SQLite cache, `backupset.db`, under
`/Library/Application Support/ArqAgent/cache.noindex/backups/<n>/<plan uuid>/`. It holds
each backup's folder tree with names and a hash of each file's content. `scripts/arq` next
to this file reads it read-only; no password or sudo is needed.

Invoke it by path (it isn't on `PATH`):

```bash
~/.claude/skills/arq/scripts/arq versions zed/.config/zed/settings.json
```

```bash
arq records [--limit N]              # backups Arq keeps, oldest first: date, files, size
arq versions PATH                    # one row per run of backups with the same content
arq find PATTERN                     # every path with that name, in any kept backup
arq ls FOLDER [--at 'YYYY-MM-DD HH:MM']   # a folder in the latest backup at or before then
```

- **Paths are local paths**, relative to the current folder or `~`, even for files that no
  longer exist. Symlinks are resolved first (`~/.config/zed` points into `~/Code/Dotfiles`,
  which is where Arq saw the file). Only paths inside the backed-up folder (`/Users/repoles`)
  work, and `~/Library` is excluded except `~/Library/Mobile Documents`.
- `find` patterns are shell-style, matched against the whole name, case-insensitively:
  `settings.json`, `'*.sqlite'`, `'*invoice*'`. It takes about a second. `(gone)` marks a path
  missing from the latest backup.

## Reading `versions`

```
first seen        last seen         backups   stored  content
2026-11-09 20:06  2026-11-23 20:06       15      612  009065e4f552
2026-11-24 20:00  2026-12-01 21:06       20      692  f226b4486054
2026-12-01 22:06  2026-12-02 10:00       13           (absent)
```

- A version **changed between the backup before "first seen" and "first seen"**: backups
  run about hourly while the Mac is awake, and older ones are thinned by the retention
  rules, so the timing is only as precise as the backups kept.
- **To get a version back, any backup from "first seen" to "last seen" holds it.** For a
  deleted file, that is the last row before `(absent)`.
- **The same `content` id means identical content**, also when a file returns to an earlier
  state. It is derived from Arq's keyed hashes, so it can't be compared with a hash of a
  local file: there is no way to tell from the index which version matches the disk.
- `stored` is the compressed, encrypted size, not the file's real size. Real sizes, dates
  and the contents themselves are in encrypted data that only Arq Cloud Storage holds.
- A backup taken before a file was restored still shows it absent. That changes at the next
  backup.

## Restoring: done by the user in Arq

The index cannot restore anything. Give the user the exact backup and path, and these
steps:

1. Open Arq → **Restore** → "Arq Cloud Storage" → "Main Backup".
2. Pick the backup (date and time from `versions`) and browse to the file.
3. Restore it **to another folder** (e.g. the Desktop), never over the current file.

Then compare it with the current file (`diff -u current restored`), report the
difference, and ask before bringing any of it back.

## Raw SQL

For questions the commands don't cover, open the index read-only:
`sqlite3 "file:$(ls /Library/Application\ Support/ArqAgent/cache.noindex/backups/*/*/backupset.db)?mode=ro"`.

- `backup_records` (one per backup, `date_created` in epoch seconds) →
  `backup_record_tree_refs.referred_to_tree_id` is the root tree of the backed-up folder.
- `tree_tree_refs (referring_tree_id, name_id, referred_to_tree_id)` are subfolders;
  `tree_packed_blob_refs` / `tree_unpacked_blob_refs` (`blob_index` orders the chunks) →
  `packed_blobs` / `unpacked_blobs` are file contents. Names come from `names`; a name like
  `foo/xattrs` or `foo/acl` is metadata of `foo`, not a file.
- Trees are shared between backups when nothing below them changed.
- The local path of each backed-up folder is `backupFolderPlansByUUID.<uuid>.localPath` in
  the `json` column of `backup_plans` in `ArqAgent/server.db`. **That database also holds
  the storage and encryption passwords**: select only the fields needed, never `*`.
- The schema is undocumented and was read from Arq 7 in December 2026. If the script fails
  with an SQL error after an Arq update, check the schema before trusting any query.

## Privacy

This indexes the user's whole home folder. Look up what the question needs, and don't put
file names or paths from it in commits, artifacts or anything outward-facing unless asked.
