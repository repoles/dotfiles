---
name: wacli
description: >-
  Read, search and send WhatsApp messages from the local `wacli` store (a WhatsApp CLI
  backed by a synced SQLite DB). Use for ANY question or action about WhatsApp — e.g.
  "what did <person> say about X", "did anyone message me today", "find that WhatsApp
  message with the link", "send a WhatsApp to <person>", "what's in the <group> group",
  "download that photo someone sent me".
---

# WhatsApp CLI (`wacli`)

`wacli` keeps a **local SQLite mirror** of the linked WhatsApp account and sends through
it. Binary from Homebrew; docs: https://wacli.sh

## Two accounts — resolve which one before anything else

| account | store | whose |
| --- | --- | --- |
| `avant` (default) | `~/.local/state/wacli-avant` | work |
| `pessoal` | `~/.local/state/wacli-pessoal` | personal |

Both are declared in `~/.wacli/config.yaml`, stowed from `wacli/.wacli/` in the Dotfiles
repo (`~/Code/Dotfiles`).
That path is fixed: wacli reads `XDG_STATE_HOME` but never `XDG_CONFIG_HOME`, so the
config cannot live under `~/.config` (upstream issue #426).

`--account NAME` picks one; with no flag everything hits `avant`, the `default_account`.
Store precedence is `--store` > `--account` > `$WACLI_STORE_DIR` > config, so a stray
`WACLI_STORE_DIR` in the environment silently overrides the account, which is why the
Dotfiles `exports.fish` deliberately doesn't set it. `wacli doctor` prints the STORE
actually in use; check it when in doubt.

**The two stores hold different contacts and different chats.** Reading the wrong one
produces a confident wrong answer; sending from the wrong one puts a personal message in
a work thread or the reverse. When the request does not make the account obvious, ask.

Do **not** memorize the command surface — it is large and versioned. Every level is
self-documenting (`wacli <group> --help`, `wacli <group> <cmd> --help`) and every
command takes `--json`. This file covers only what `--help` does *not* tell you.

## The local DB is a snapshot — check freshness first

There is no LaunchAgent, but the user may keep a `wacli sync --follow` running by hand in
a terminal tab. **Check first** whether one owns the store (swap `avant` for `pessoal`):

```bash
pid=$(sed -n 's/^pid=//p' ~/.local/state/wacli-avant/LOCK 2>/dev/null)
ps -o command= -p "$pid" 2>/dev/null | grep -q -- 'sync --follow' && echo follow
```

(`LOCK` outlives the process that wrote it, so the `ps` is what proves it is running.)

- **`follow` printed:** the store is live. Read it directly; do **not** run `sync --once`,
  which would only wait for the lock and fail.
- **Nothing printed:** the DB only holds what the last sync pulled, so **answering "did
  anything new arrive?" from a stale DB produces a confident wrong answer.** Sync as below.

```bash
wacli doctor            # STORE, AUTHENTICATED, CONNECTED, LAST_SYNC, MESSAGES, CHATS
```

**`LAST_SYNC` is not when the last sync ran**: it is the timestamp of the newest message in
the store. A quiet hour looks exactly like a stale store, so it cannot prove freshness. If the
question is about *recent* activity and no `--follow` is running, always sync before
answering — and say that you did:

```bash
wacli sync --once --presence-mode quiet     # sync until idle, then exit
```

- `--once` is essential: the default `--follow` runs until Ctrl+C and will hang the call.
- `--presence-mode quiet` avoids broadcasting "online" to contacts while syncing.
- Budget ~40s minimum: it connects, drains, then waits out `--idle-exit` (30s default)
  before quitting. Give the call a generous timeout instead of killing it early.
- **stderr is noisy on a healthy sync.** Floods of
  `[ERROR] ... Unable to verify ciphertext mac: mismatching MAC in signal message` and
  `stored message <id> ... without content: unhandled payload protocolMessage` are normal
  for a linked (non-primary) device and are not failures. Judge the run by its exit code
  and the closing `Idle for 30s, exiting.` / `Messages stored: N` lines — never report a
  sync as broken because `[ERROR]` appeared.
- **A clean sync can still miss a message.** The linked device sometimes never receives
  one (likely one of those MAC failures), and nothing recovers it: `history backfill` only
  asks for messages *older* than the oldest stored. When the user says something arrived
  and it is not there after a sync, check the other account too, then ask them to paste or
  forward it — do not insist that nothing came.
- A store that has not synced for days takes several minutes to drain; run that sync in the
  background.
- Historical questions ("what did we agree in March?") need no sync — but old messages
  may simply never have been pulled. `wacli history coverage` shows the real range per
  chat; `wacli history backfill --chat <JID>` requests more from the primary device.

## One process per store

The store takes a lock. What a write does when the lock is taken depends on who holds it:

- **A `sync --follow` holds it:** `send`, `messages edit`, `media download`, `chats`
  read/state changes, `presence` and `contacts save|check` are handed to it over
  `.send.sock` in the store, and that works. But they try the lock first, honouring
  `--lock-wait`, so **leave `--lock-wait` out**: with `--lock-wait 60s`, every send
  stalls 60s before being handed over. Commands that are not handed over
  (`messages revoke`, `history backfill`, `groups refresh|info`, `sync`) fail with
  *"store is locked"*; ask the user to stop the tab (Ctrl-C) for a moment, and to
  start it again afterwards. `messages edit` *is* handed over: editing never needs a stop.
- **A `sync --once` or nothing holds it:** a `--once` sync does not take handed-over
  writes, so pass the global `--lock-wait 60s` on every write (`send`, `sync`,
  `media download`) to wait it out.

Reading `wacli.db` with `sqlite3` directly: while a `--follow` runs, open it with
`?mode=ro`. `?immutable=1` skips the WAL and misses the newest messages. With no sync
running, only `?immutable=1` opens it.

In a script that sends several items, check at the end that every one reported success
instead of letting a `set -e` abort halfway with part of the batch delivered. In that
script, send stderr to a file rather than `2>/dev/null` (a silent `2>/dev/null | jq` once
hid a failed send), and once it finishes, confirm in `messages list` that everything
arrived.

The Bash tool's shell is zsh, which does not word-split parameter expansions:
`${cap:+--caption "$cap"}` becomes **one** argument and wacli rejects it as
`unknown flag: --caption ...`. Use an `if` with two commands, or an array.

## Default to read-only

Exploration must not be able to send anything. Prefix read sessions:

```bash
WACLI_READONLY=1 wacli messages search "deploy" --limit 20
```

Anything that would touch WhatsApp or the store then fails with *"read-only mode: command
would intentionally modify..."* — including `sync`. Drop the var only for the one command
that is meant to write.

## Sending — outward-facing and effectively irreversible

A sent message reaches a real person instantly. `wacli messages revoke` exists but only
works on your own recent messages, and recipients still saw the notification.

- **Confirm account, recipient and exact text with the user before every `send`.** Show
  what will go out, verbatim, who receives it, and which account it leaves from. Never
  send on inferred intent.
- Resolve the recipient *first* rather than trusting a name to match. `--to` accepts a
  JID, a phone number, or a contact/group/chat name; when a name is ambiguous `wacli`
  reports the matches and `--pick N` chooses one. Show the matches to the user and let
  them pick — do not guess with `--pick`.
- **Never bulk-send.** One recipient per confirmed request; a loop over contacts is spam
  and risks the account.
- **Space out consecutive messages** to the same recipient (text + files, several files).
  The user worries that Meta flags automated bursts and blocks wacli or the number itself.
  - **A follow sync with `--send-spacing` in its `ps` command line:** the sync already
    waits that gap between handed-over sends, across every session. Send one after
    another, with no `sleep`; each `send` returns only once its turn has come and it
    went out.
  - **Otherwise:** wait a random 3–25 s between sends yourself, e.g.
    `sleep $((3 + RANDOM % 23))`. Put the sends in a script and run it in the background,
    since a foreground `sleep` is blocked in the session.
- **Open the draft with a greeting**: the period of the day and the person's name ("Boa tarde,
  Jéssica!"). When their request opened with a greeting, return it. Only a reply in an exchange
  still going back and forth within minutes goes without one. Put it in the draft shown for
  confirmation; adding it later means editing a message already delivered.
- `--message-escapes` is required for `\n` to become a real line break.
- **Quote (`--reply-to`) only when it disambiguates**: when messages on *other* subjects came
  after the one being answered. If the last messages are all on the same subject, send
  without a quote. When the person sent several separate requests in a row, each answer
  quotes its own request, the last one included; a message that only adds to the previous
  one is not a new request. Decide before the first send and show the quoted message in
  the draft: an edit cannot add a quote, so fixing it means revoking and resending.
- `send text|file --reply-to <MsgID> --reply-to-sender <JID>` quotes correctly on the phone,
  but the sent row in the local store has no `quoted_msg_id`. That is not a failure.
- `--reply-to` fails with *"stored message has no supported text content"* when the quoted
  message has no text (it shows as `(message)`). Send without the quote and mention the
  person instead.
- A contact's chat can exist under both the phone JID (`...@s.whatsapp.net`) and a LID
  (`...@lid`); sends often go out to the LID but land in the same conversation. List and
  search by both JIDs.
- **Mentions in a group go by LID, not phone number**: others' messages show
  `@220559606546647`, not `@5531...`. Look the LID up by phone (read-only):
  `sqlite3 "file:$HOME/.local/state/wacli-<account>/session.db?mode=ro" "select * from whatsmeow_lid_map where pn like '%<phone>%'"`,
  then put `@<LID>` in the text **and** pass `--mention <LID>@lid`.
- Other writes are equally real: `chats mark-read`, `send react`, `presence`, `groups`.
  Same confirmation rule.

## Recipes

```bash
# Who has unread / recent traffic
wacli chats list --unread --limit 20
wacli chats list --query "family" --json

# Name → JID (needed by every --chat flag)
wacli contacts search "maria" --json

# Groups: a group's name in `chats list` can be stale (it may show a member's name),
# so `chats list --query` misses it. `groups list` reads the local DB and works under
# WACLI_READONLY; `groups info` / `groups refresh` are live and write the store.
wacli groups list --json | jq '.data[] | select(.Name | test("protheus"; "i"))'

# Find a message, then read around it
wacli messages search "invoice" --after 2026-08-01 --limit 20 --json
wacli messages context --chat <CHAT_JID> --id <MSG_ID> --before 10 --after 10

# One chat's recent history
wacli messages list --chat <CHAT_JID> --limit 50 --asc --json

# Media (`messages search` refuses an empty query, so list and filter instead)
wacli messages list --chat <CHAT_JID> --limit 200 --json \
  | jq '.data.messages[] | select(.MediaType == "image")'
wacli media download --chat <CHAT_JID> --id <MSG_ID> --output <path>
```

`--full` disables table truncation; prefer `--json` whenever the text body matters, since
tables cut it.

**Voice notes can be heard** — never say they can't. The ask often lives in the audio, so
transcribe recent ones before summarizing a conversation (local whisper.cpp, nothing
leaves the machine):

```bash
wacli --lock-wait 60s media download --chat <CHAT_JID> --id <MSG_ID> --output x.ogg  # no --lock-wait under --follow
ffmpeg -i x.ogg -ar 16000 -ac 1 x.wav
whisper-cli -m ~/.cache/whisper/ggml-large-v3-turbo-q5_0.bin -l pt -nt -np -f x.wav
```

Use that model path directly. If the model is gone, look only in `~/.cache`, or ask.
Never run a recursive `find`/`ls` over `~`: it walks into Downloads, Pictures, Desktop
and Documents, and macOS prompts the user for access to them.

A request sent "no particular" / "no privado" means the direct chat, not the group.

## JSON gotchas

All output is the envelope `{success, data, error}` — check `.success`, read `.data`.
The shape under `.data` is **not** uniform:

- `chats list`, `contacts search` → `.data` is an **array**, keys `snake_case`
  (`jid`, `name`, `last_message_ts`, `unread_count`).
- `messages list`, `messages search` → `.data.messages` is the array, keys **PascalCase**
  (`ChatJID`, `MsgID`, `SenderName`, `Timestamp`, `Text`, `MediaType`, `LocalPath`).
  `.data.fts` reports whether real full-text search was used or it fell back to `LIKE`.

Use `DisplayText` for rendering (it resolves system events); `Text` is the raw body.
`Revoked` / `DeletedForMe` rows still exist — filter them out when summarizing a
conversation.

- **A media caption is never in `DisplayText`.** For any image, video or document,
  `DisplayText` just says "Sent image" / "Sent video" / "Sent document"; the caption is in
  `Text` and `MediaCaption` (a document's file name in `Filename`). When `DisplayText`
  starts with "Sent ", render `Text` instead. Requests often arrive as a screenshot with
  the whole ask in the caption, and people answer by re-sending a file with the reply in
  it, so read the caption before concluding a message has no text.
- An own (`FromMe`) message with **empty text** right after someone's question is most
  likely the user's reply that failed to decode. Do not report the question as unanswered;
  ask.

## Privacy

This is the user's personal message history. Read what the current question needs, quote
sparingly in summaries, and never paste chat content into an artifact, a commit, a
webhook, or any other outward destination without the user asking for exactly that.
