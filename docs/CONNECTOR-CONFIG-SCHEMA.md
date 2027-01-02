# Connector Config Schema (SSOT)

Discord, iMessage, Slack and Telegram run inside the MASC server. Credentials
and paths use each connector's documented configuration reader. Discord reads
its saved credential file, else the server process environment. Slack reads no
token from the environment: each Keeper's own Slack app keeps its tokens in an
app file under the base path. Telegram first
reads the environment value (including an explicit blank); only an absent value
falls back to its runtime.toml override. Telegram binding path resolution then
skips blank values and tries the next alias/default. Relative binding and audit
paths resolve against the effective base path.
The dashboard exposes connection state, setup instructions and Keeper bindings.

## Connector settings

### Discord (in-process gateway)

The Discord connector runs **inside the server process**.
Module: `lib/server/server_discord_in_process_gateway.{ml,mli}` plus
the gate-state extension in `lib/gate/channel_gate_discord_state.{ml,mli}`.

An enabled Discord gateway requires a bot token. A token saved through
the dashboard takes precedence over the server process's `DISCORD_BOT_TOKEN`.
Blank values are absent. A disabled connector provides no send credential.
Changing a shell variable cannot update an already running process.

The trigger policy is not an env var. Which inbound messages start a turn is a
stance the operator writes down, so it is read from `[discord].trigger_policy`
in the resolved `runtime.toml` and nowhere else. Closed sum: `mention_only`,
`mention_or_thread`, `user_only:<discord_user_id>`, or `all`. Use the complete
positive unsigned 64-bit decimal user ID with no leading zero. The settings
editor and binding API require valid IDs. An existing `user_only` rule
in `runtime.toml` may contain a malformed nonempty ID. It matches nobody and
stays visible. The gateway warns on startup about it. Channel and server rules
and bound DMs still work. Replace the ID in the file or the settings editor.
An unknown policy, an empty `user_only:` ID or malformed TOML prevents startup.

A missing `runtime.toml`, a missing `[discord].trigger_policy`, or a blank
value are three ways of saying unset and yield the default
(`mention_or_thread`).

A save through the server takes effect without a restart, whichever screen or
command wrote the file: `Server_runtime_config_broadcast` reads the policy from
every committed text, and the gateway client asks for the policy in force
before every step, so it decides the next inbound message. A saved policy that
does not parse is logged and leaves the one in force.

The connector status JSON reads the policy in force
(`Channel_gate_discord_state.status_json`), including while the gateway is
disconnected.

Slack uses the same rules and file reader (`Connector_trigger_policy`)
with its own policy parser.

Channel→keeper bindings: `Channel_gate_discord_state.bind` / `unbind` write to
`.masc/connectors/discord/bindings.json` under the base path. The dashboard mutates bindings through the
HTTP routes `/api/v1/gate/connector/bind?name=discord` and
`/api/v1/gate/connector/unbind?name=discord`, which remain functional.

#### Choosing a model for a Discord message

The [question and reply commands](KEEPER-USER-MANUAL.md#pick-a-model-for-one-discord-question)
are text in a Discord message. They need no application command registration.
Both messages must meet the binding's normal trigger. A non-triggering control
is excluded from passive capture and wake. Only an original human message can
open or confirm a list. The gateway checks the guild, channel or thread, binding,
Keeper, author, bot and the Discord ID of the posted list. It discards pending
menus on restart and keeps a bounded set of recent menu IDs to recognize late
replies. Use the explicit command on every reply.

The gateway offers the models of the order the registered operator Keeper uses. An
order with one model offers one. To offer more, add steps to that order, or move the
Keeper to an order that has them (`[runtime.assignments]`). Equal names share one entry,
in the order they are called now. Account IDs, endpoints and the models of the spare
order stay out of the menu.
The gateway rechecks the dispatch snapshot before accepting a reply. A queued
preference is checked against the current Keeper and its order again at execution.
Accounts that rest still move behind the others, and going on to the spare order and
continuation ownership still apply.

Upgrade the gateway and operation readers together. Readers understand plain
v5, attachment v6 and confirmed text v7 sources. A v7 source carries
`question_message_id` for quoting the original post and `model_choice`
(null for explicit automatic routing). The confirmation owns idempotency and
reply delivery. Drain pending v7 operations before rolling back to an older
reader. The menu writes no binding or runtime configuration.

#### Binding rows

The Discord file is an array of rows. Telegram and iMessage keep their
channel → keeper object. Slack keeps no rows (see Slack below).

```json
[
  { "target": { "kind": "channel", "id": "123" }, "keeper_name": "k1",
    "unmentioned": "wake" },
  { "target": { "kind": "server", "id": "456" }, "keeper_name": "k2",
    "trigger": "mention_only", "unmentioned": "ignore" }
]
```

`target.kind` is `channel` or `server`. `trigger` takes the values of
`[discord].trigger_policy` and is absent when the row inherits it.
`unmentioned` is what the row does with a message that does not start a turn:
`passive` records it as conversation the Keeper reads when it is next called
there, without queueing or waking anything; `wake` records it and wakes the
Keeper; `ignore` drops it. An unknown field or value, a repeated
target, and the former object shape are decode errors: the connector status
reports them and no row answers until the file is rewritten. Upgrading from
the former shape: move the old `bindings.json` away (or delete it) before
re-binding. Bind and unbind read the file first, so while it is still in the
old shape they are refused without overwriting it. A missing file reads as
the empty list, so no converter is needed.

A message is answered by the row of its channel, else of its thread's parent
channel, else of its server. A direct message has no server, so only its
channel row answers it.

- A row's `trigger` replaces the connector policy for its messages. A bound
  direct message without one starts a turn on every message a person wrote.
- A bound message that does not start a turn is recorded as conversation
  (`passive`), recorded and queued for the Keeper (`wake`), or dropped without
  a record (`ignore`). The next turn of the same channel or thread quotes up to
  eight passive messages that no succeeded turn has read; `keeper_surface_read`
  returns all of them.
- A reaction that a person or another bot puts on a message starts no turn
  under any trigger policy. A `passive` or `wake` row records it without
  queueing or waking anything, and an `ignore` row drops it. The next turn
  whose message is newer than the reacted-to message quotes up to eight
  recorded reactions, counted apart from the eight messages. The bot account's
  own reactions are not recorded, and removing a reaction records nothing.
  `keeper_surface_read` marks these rows with a `reaction` field and leaves
  them out of a participant's `message_count`.
- Under `mention_only` and `mention_or_thread`, a reply with the reply ping on
  to a message the bot account posted calls the bot as an `@mention` typed in
  the text does. Keepers and the operator post through that one account, so the
  replied-to message need not be the answering Keeper's: the row that answers
  the channel picks the Keeper, as it does for a mention. A reply with the ping
  off and no typed `@mention` does not call the bot: outside a thread under
  `mention_or_thread`, or anywhere under `mention_only`, it starts no turn. A
  bot or webhook starts no turn by a mention or a reply under `all`,
  `mention_only` or `mention_or_thread`. A message that starts no turn follows
  the row's `unmentioned` value, so on a `passive` row it does not wake the
  Keeper.
- A server row covers the channels of its guild. Discord names a channel's
  guild only on the messages and channel lists it sends, so the gateway writes
  each channel → guild relation it learns to `channel_guilds.jsonl` beside
  `bindings.json`: one `{"channel_id", "guild_id"}` line per new or changed
  relation, one append per guild's channel list. The file is a cache of what
  Discord said, not a setting. Without it, a restart forgets which channels a
  bound server covers until the directory refresh has listed every guild
  again. The server caches the first successful read. If the read fails or a
  row is invalid, connector status reports the error. The next registry access
  retries the read, and lookups can still use relations learned from Discord
  in the meantime. Repair or remove the failed cache and appends can resume
  after a successful load. Relations learned during the failure take
  precedence over older rows. A message or refresh that names a relation
  missing from the file retries the write. Connector status also reports
  append errors.

HTTP. Every connector with rows takes `{"channel_id", "keeper_name"}`. A bind
or unbind for `slack` answers 400: Slack keeps no rows. Discord also takes
`target_kind` (`channel` or `server`) with `target_id` in place of
`channel_id`, and the row's `trigger` and `unmentioned`; both are optional and
default to inheriting the policy and `passive`. Binding a channel or server again
replaces its row, stance included. `unbind` takes `channel_id` or
`target_kind` with `target_id`, and `keeper_name` to remove the row only while
that Keeper owns it. Another connector given `target_kind`, `target_id`,
`trigger` or `unmentioned` answers 400.

Discord checks the channel or server ID and any `user_only` ID on every bind,
including replacements. A malformed ID returns HTTP 400. Existing rows with
malformed IDs remain visible and can be unbound using their stored target.
A stored `user_only` with a malformed ID never matches an author. The row's
`unmentioned` behavior still applies.

Before downgrading, pause Discord intake and drain pending work. Check
the `pending` table in `discord_passive_inbox.sqlite3` as well. The replay
list omits receipts whose original Keeper cannot be established. New rows
include a `recipient`. Older readers expect five fields and reject a Keeper's
whole list on an incompatible row. They can also replay old rows by name
after a change of owner. Keep a reader that checks ownership if any rows
remain. Preserve the recipient information.

Status. `configured_bindings` is the channel rows every connector with rows
reports. Slack's status has no binding fields, and its GraphQL `bindings` is
`null`.
Discord's status also has `configured_targets`: every row, channel and server,
as `{target_kind, target_id, keeper_name, trigger, unmentioned}` with `trigger`
null when the row inherits the policy.

The operator configures the Discord application and bot permissions in the developer portal.
Copy [Discord IDs](https://docs.discord.com/developers/reference#snowflakes) as
decimal strings. MASC accepts positive IDs in the unsigned 64-bit range with
no leading zero. Keep the complete ID, including for mentions, replies and
invitation links.

1. Choose **New Application** in [Discord applications](https://discord.com/developers/applications).
2. Store the Bot tab token in the dashboard credential file or set `DISCORD_BOT_TOKEN` for the server process.
3. Enable **Message Content Intent** on the Bot tab to read message content and attachments in ordinary guild messages. Enable **Server Members Intent** for List Guild Members. MASC calls it to refresh member names, and for `keeper_surface_read` `mode=members` without a `query`; without the intent Discord refuses both.
4. OAuth2 URL Generator → `bot` scope with View Channels, Send Messages, Send Messages in Threads, Embed Links, Attach Files, Read Message History and Add Reactions → invite. Without Attach Files, a post that carries files is refused by Discord.
   When a Keeper's queue takes a message, MASC marks that message with 👀 and posts no receipt text. The mark needs Read Message History and Add Reactions. If Discord refuses it, the message gets no mark: the server logs the refusal and counts it as `receipt_reaction_error`. The Keeper's turn is queued either way. If a bot was invited without these two permissions, grant them to its role in the server or in the channel's permissions.
5. When changing the process environment, restart the server to load the token. Confirm the bot identity in connector status.

### Discord messages, files and controls

The channel or server binding selects a Keeper. Discord uses no Slack
registration or guest code. The original message fixes its author, route,
content and attachment IDs. The gateway keeps the readable text of
[Components V2](https://docs.discord.com/developers/components/reference),
including sections, collapsible content and image descriptions, alongside
embeds and poll data. Only final poll results are definitive. A component's
internal value never becomes an instruction.

Discord can [omit a file from the attachments array](https://docs.discord.com/developers/resources/message#message-object)
when a component references it. A visible gallery, thumbnail or file can
carry its own [attachment ID](https://docs.discord.com/developers/components/reference#unfurled-media-item).
MASC retains that ID after checking the channel and CDN path. A hidden or
conflicting entry is withheld. A remote image description can be read
without retrieving the remote URL. If Discord omits a size for a component,
the remaining allowance for that kind of file bounds the read.

A turn rechecks the binding and asks Discord for the **same** message to
resolve [signed attachment links](https://docs.discord.com/developers/reference#signed-attachment-cdn-urls).
It checks the author, channel, message and requested attachments. An edit
cannot silently add a file to a queued turn. The bot needs access to the
channel and its message history. Supported images, documents, text, sounds
and videos use the same per-kind limits as Slack. Existing image-only
receipts retain that restriction. The accepted user row retains the files
and reports unavailable inputs. Resuming the turn reuses that row.

For [Gateway interactions](https://docs.discord.com/developers/interactions/receiving-and-responding),
leave the application’s Interactions Endpoint URL unset. An operator Keeper
can send one `masc_ask` question with buttons, an overflow menu, a string
select or a text modal. The adapter uses Components V2 and sends an initial
callback before waiting for the answer queue. The recorded message, actor,
channel, guild and active binding determine whether a reply can settle
the question. An open modal or a deferred response leaves it unanswered.
See the [Keeper skill](../skills/discord-keeper/SKILL.md) for examples.

During a reply MASC edits a preview, respecting Discord's
[rate-limit signals](https://docs.discord.com/developers/topics/rate-limits).
Slack and Discord read `transport.connector_preview_interval_sec` from
`runtime.toml` at the start of a reply. This positive interval (shipped
value `1.0` second) batches live previews. Final answers skip the local
delay. A provider's requested wait takes precedence.
Before each write, including a retry after a 429, MASC checks the active
installation and channel binding. A specific thread binding takes precedence
over its parent and the server. The delivery record distinguishes
the text already posted from files or follow-up messages that failed.

#### Explicit Discord layouts

The `components` field of `keeper_surface_post` accepts a presentation on the
Discord surface. Its first Text Display contains the approved mentions and
`content`. Additional Text Displays, Sections, Thumbnails, Media Galleries,
Files, Separators, Containers and Collapsibles can share a single message.
Action Rows and Section accessories can hold HTTPS links and link menus.
Only the host's `masc_ask` path can receive selections or written answers.
Expanding a disclosure changes the reader's view locally.

Use `attachment://<attachment_id>` inside a component and list the ID in
`attachment_ids`. MASC resolves these references in upload order and displays
the remaining files at the end. The wire names are `file-1.png`,
`file-2.ogg` and so on, using each format's extension. Include captions in
the approved layout. Stored filenames do not become captions.
Keep a native voice message separate.
An explicit document keeps the supplied layout and does not apply the
automatic chart and table conversion. See the [layout examples](../skills/discord-keeper/SKILL.md).
The one-message budget includes the first display and any implicit files.
The [Create Message limit](https://docs.discord.com/developers/resources/message#create-message)
of 25 MiB includes the JSON and multipart overhead.

### File approval on Slack and Discord

On an ordinary `keeper_surface_post` with files, MASC binds the approved
file order, IDs, redacted names, sizes and MIME types to the Gate request.
The host writes `upload_metadata`. A tool caller cannot supply it. Delivery
checks the stored bytes and attributes. Slack uses the approved name for both
the filename and title. The connector timeline shows the name used for
delivery.

An unnamed upload gets a positional name such as `file-1.png`. The same rule
applies when reopening an earlier approval that contains only attachment IDs.
Adding a filename to a previously stored blob cannot publish that later name.
Discord voice messages and component documents keep their own naming rules.

### Discord file input

Set `discord_files.download_deadline_sec` in `runtime.toml` to a positive
number of seconds (shipped value `10.0`). The files of one message share it:
finding the message and downloading each file. A file still unread when it runs
out reaches the Keeper as a line that names it as not read, and the turn starts
with the rest.

### Discord file output

Set `discord_files.upload_timeout_sec` in `runtime.toml` to a positive
number of seconds (shipped value `10.0`). The deadline covers one multipart
Create Message request, including its response. It applies to generated
files, approved posts, interactive layouts with uploads, voice messages and
operator replies. Discord may return a rate limit before the deadline.
Only an explicit rate limit permits the existing bounded retry on eligible
paths. After a transport timeout the delivery remains unconfirmed.
Check Discord before trying again.

For ordinary posts, `keeper_surface_post` accepts canonical attachment IDs
such as the `attachment_id` returned by `keeper_generate_image`. MASC checks
the Keeper's access and sizes the encoded file request from metadata before
making files durable or asking for approval. After approval MASC reads the
bytes and builds the actual multipart request before sending any leading
text. If automatic chart or table files would prevent the upload, the
original text and explicitly selected files take priority.

The final text chunk carries the files. A reply reference belongs to the
first chunk. The encoded request must fit 25 MiB. The [per-file allowance](https://docs.discord.com/developers/reference#uploading-files)
can vary with the server. Discord can still refuse an individual file.
For operator replies a request refused during preparation gets HTTP 400
before admission. An admitted request refused locally has receipt reason
`local_request_refused`. A rejection from Discord has reason
`discord_rejected`. A missing or invalid returned ID leaves the outcome
unknown.
On a partial send, check which chunks were delivered before resubmitting.

For an automatic reply, generated files and rendered figures can span
several messages. MASC retains files within `attachments.max_video_bytes`
and partitions them in order. Each group fits the Discord file count and
encoded request size, including its reply reference. An upload that cannot
fit by itself reports a local refusal. A chart or table that cannot be
converted keeps its source text. The original reply target and the current
binding are checked for each send. A 429 retry reuses the prepared body.
A missing table file makes the answer incomplete when it contains rows
omitted from the text. An image failure can leave a complete text answer
and a separate file delivery error.

With `as_voice_message = true` and one audio id, such as the `attachment_id`
`keeper_voice_clip` returns without playing it on the host, the bot sends a
Discord voice message with a playable waveform. Discord allows no text on a voice message, so the text goes
first as its own message. After approval MASC transcodes the audio with
`ffmpeg` (which must be on the server's `PATH`) to mono 48 kHz Opus in Ogg, as
Discord's clients send, and computes the waveform from it. MP3, WAV, Ogg, M4A
and WebM are accepted; MIDI holds notes, not sound, so it is refused before
approval and goes out as a file instead.

A Keeper that writes music in alphaTex makes these files with
`keeper_music_render`: a PNG of the score (staff and tab), a `.mid` and, on
request, WAV audio, each returned as an `attachment_id`. FluidSynth
(`fluidsynth` on the server's `PATH`) plays the WAV with the SoundFont that
runtime.toml's `[tui] midi_soundfont` names; without that setting alphaTab
plays it with its small built-in one, and the result's `audio` field says
which. When the host cannot play that SoundFont, a call with audio fails and
says so; the score and the `.mid` render without audio. A render whose files
pass the attachment store's limits (20 MiB a file, and 20 MiB of a Keeper's
temporary attachments together) is refused with nothing stored, before the
server reads the files. WAV grows with the music, so the tool passes the
largest WAV the store could keep (the smaller of the per-file limit and the
Keeper's temporary budget) to `masc-alphatex`, which leaves no file when the
music is longer than that. The tool runs the server host's `masc-alphatex`, so
an operator installs or updates it with `scripts/install-alphatex.sh`; without
it the tool reports a missing dependency.

### iMessage (in-process gateway)

The iMessage connector runs **inside the server process**. Modules:
`lib/server/server_imessage_in_process_gateway.{ml,mli}`, the gate-state module
`lib/gate/channel_gate_imessage_state.{ml,mli}`, the chat.db reader
`lib/gate/imessage_chat_db.{ml,mli}`, and the sender
`lib/gate/imessage_applescript.{ml,mli}`; env reads live in
`lib/config/env_config_imessage.{ml,mli}`.

macOS only, and there is no token. macOS authorizes the process itself, so what
this connector needs is a permission grant rather than a credential.

| Env var | Required | Notes |
|---|---|---|
| `MASC_IMESSAGE_REPLY_MODE` | no (default `self-chat`) | `self-chat` or `source-chat`. An unrecognised value is a configuration error and the gateway does not start; it is never coerced to the default. A typo that quietly routed replies elsewhere would only be visible to whoever wrongly received them. |
| `MASC_IMESSAGE_SELF_CHAT_GUID` | no | The note-to-self chat to answer in. Left unset, the connector resolves it from chat.db and keeps looking on every poll, because that conversation may not exist yet when the server boots. Set, it needs no look, so replies go out even while chat.db cannot be read. |
| `MASC_IMESSAGE_POLL_INTERVAL_SEC` | no (default `2`) | Accepted range 0.5–300 seconds. Unparseable or out of range is a configuration error, not a silent fallback to the default. |
| `MASC_IMESSAGE_CURSOR_PATH` | no | Default `.masc/connectors/imessage/cursor.json` under the base path. Holds the last delivered `message.ROWID`. A cursor file that cannot be read stops startup rather than restarting from zero, which would redeliver every message Messages.app has ever stored. |
| `MASC_IMESSAGE_CHAT_DB_PATH` | no | Default `$HOME/Library/Messages/chat.db`. Exists so tests can read a fixture. |

Bindings work like every other connector:
`.masc/connectors/imessage/bindings.json` under the base path, mutated through
`/api/v1/gate/connector/bind?name=imessage` and the matching `unbind`.

#### Setting it up

1. Give **the terminal that runs the masc server** Full Disk Access: System
   Settings → Privacy & Security → Full Disk Access. The grant follows the
   process that reads the file, which is the server.
2. Sign in to Messages.app and leave it open, so chat.db keeps receiving rows.
3. Start the server. Without the grant it boots normally and this connector
   alone stays down, with the reason in the log and in the connector's `error`
   field.
4. Bind a conversation to a Keeper. In the dashboard:
   **Connectors → iMessage → Quick Bind**.

The channel id is the conversation's `chat_identifier`. For a one-to-one chat
that is the other party's phone number or email address.

#### Text messages from an iPhone (SMS, MMS, RCS)

An iPhone can show its text messages on a Mac, and Messages.app then stores them
in the same `chat.db`. The connector reads them like iMessages, so a Keeper gets
the texts of every conversation bound to it. One binding covers both: a
one-to-one chat has the bare phone number as its `chat_identifier` for iMessages
and for texts.

1. Sign in to the same Apple Account on the iPhone and on the Mac.
2. On the iPhone open Settings → Apps → Messages → Text Message Forwarding and
   turn on this Mac. With Messages in iCloud on, there is nothing to turn on.
3. Bind the phone number of each person who may write to the Keeper.
4. Set the reply mode to `source-chat`. In `self-chat` the answer goes to your
   own note-to-self chat and the person gets nothing.

Things to know before you bind a number:

- The iPhone must be on and connected, because it carries the texts.
- An answer is an ordinary text from your number. Your carrier may charge for
  it, and a long one goes out as several texts or as a multimedia message.
- The number shown on a text can be forged. The answer goes to the real owner of
  that number, but the words may be someone else's. The Keeper sees the service
  Messages.app stored for texts, such as `SMS` or `RCS`. An absent service
  means iMessage or an unknown service.
- If the same message arrives once as an iMessage and once as a text, the
  connector processes both deliveries and may reply twice.
- Pictures are not read.
- Do not bind your own number.
- Messages.app reports that it took a text, not that the network delivered it.

The steps on the iPhone are Apple's:
<https://support.apple.com/en-us/102545> (read 2026-12-26).

#### Two things that surprise people

**Replies do not go back to the sender by default.** `self-chat` answers in
your own note-to-self conversation. That is the quiet default on purpose: a
Keeper answering in `source-chat` writes into whatever conversation asked,
including a group chat. Set `MASC_IMESSAGE_REPLY_MODE=source-chat` to answer
where the message came from. In `self-chat` with no note-to-self conversation
resolved, the connector reports `available: false` and refuses to send rather
than picking a conversation for you.

**An unbound conversation leaves no trace.** Messages.app holds the operator's
whole personal correspondence, so a conversation nobody bound is dropped
without a log line. The cost is that masc does not list a group chat's opaque
`chat_identifier`: binding a group chat needs that identifier from outside masc.

#### Checking that it works

`GET /api/v1/gate/connector/status?name=imessage` reports these fields:

| Field | Healthy |
|---|---|
| `chat_db_readable` | `true` — the grant is in place |
| `poll_state` | `polling` |
| `connected` | `true` |
| `cursor_rowid` | rising as messages arrive |
| `self_chat.state` | `known`, in `self-chat` mode. `absent`: Messages.app holds no note-to-self conversation. `unreadable`: looking for it failed, and `self_chat.reason` says why. `not_looked_up`: the connector has not started |
| `runtime_bindings_count` | at least 1 |
| `error` | empty |

This connector never reports `stale`. Liveness is a value the poll fiber
publishes.

### Slack (in-process gateway)

Slack messages and actions arrive through **Socket Mode** in the server
process. The app needs no inbound events URL. Separately,
[Sign in with Slack](https://docs.slack.dev/authentication/sign-in-with-slack/)
uses the account server's `/auth/slack/link/callback`. See
[the setup guide](guides/slack-keeper-app.ko.md) for both registrations.
The gateway uses `lib/server/server_slack_in_process_gateway.ml`,
`lib/gate/slack_gateway_state.ml` and `lib/server/server_slack_connector_config.ml`.

Slack reaches a Keeper only through that Keeper's own Slack app. Each app
keeps its two tokens in its own file. Slack has no channel binding rows.

The first successful **Keeper-scoped** registration by a manager pins that
Keeper's owner to a MASC user, Slack workspace and Slack user. The manager
signs in with Slack, or sends the Keeper's app a one-time owner code by DM.
The app must be open in the workspace and must remain the same until the
registration is recorded.
Saving bot tokens, holding administrator rights, linking a personal account
and owning another Keeper do not assign this role. A legacy account link
needs a new Keeper-scoped registration. Revoking a link stops access without
freeing the owner slot for another account.

| Action | Required authority |
|---|---|
| Owner turn, ambient read, DM viewing context and rating | Registered owner with current Keeper access |
| Answer a recorded question | Registered owner of the operator Keeper, on that question |
| Approve a held tool | Registered owner in the Dashboard or TUI. Live approvals can also show buttons in the owner's Slack DM with an operator Keeper. |
| Issue or withdraw a code, revoke access | Registered owner in an authorized dashboard session |
| Ask as a guest | Redeem an unused invitation in the app's DM. The invitation and a matching Patchbay path must both be active. |
| Stop a request | Its own sender, in the same conversation and thread, under the same registration or invitation |

The dashboard lists unexpired invitations by public ID. Withdraw an unused
invitation or revoke the grant after redemption. Reinviting someone does
not transfer a queued request or approval. A private registration notice is
the only response available to someone who has not been admitted.

After an upgrade, a pending post from Slack without the original registration
cannot be sent even if approved. Check the earlier delivery record before
requesting a new post in the registered Slack conversation. MASC never fills
in a missing registration from the app that is open at approval time.

The channel path sends an admitted message to the Keeper's chat queue.
At turn opening the host checks the original registration and invitation
against current access. A guest turn runs with
principal `Nobody`. It can share the Keeper's conversation and memory.
Choose a Keeper whose context may be used for the intended audience.
A reply can contain files, tables and charts. Anyone who can read the
thread can see the reply.

For a direct Slack request, the [tool hook](../lib/keeper/keeper_outside_text.ml)
rechecks the sender even when no approval rule covers the call. Revocation
stops the next host tool call. It cannot undo work already started.
Slack can also be just the destination of a scheduled result. See
[schedule recovery](guides/slack-keeper-app.ko.md#slack-예약을-다시-만들-때)
if the schedule lacks its original registration.

In Rack, check the enabled patches for the Keeper. An invitation can create
a path from the template when none exists. Only an automatically created
operator patch includes the template's tool rules. An invitation leaves
an existing path and its rules as configured.

- Use [connector-path](../config/patch-templates/connector-path.toml) to
  select writers for the request and reply cables. Both must match a guest.
  A Gate condition can hold a request or a reply.
- Use [outside-text-guard](../config/patch-templates/outside-text-guard.toml)
  to require approval for selected effects. The host checks the tool arguments
  and the writers retained in the session against rules on all enabled patches.
  A matching rule in a turn opened by a Slack guest requires a person.
  In a later turn, the same text can still match a rule. The host checks
  each writer's current standing and who opened that turn. In an owner's
  turn, `Manual` requires a person. Both `Auto` and `Always allow` let the
  Auto Judge review first. If the rules cannot be read, an outward action
  that needs review still requires a person in either mode. If the host
  cannot read the session's writer record for that review, the tool stops.
  The ordinary tool policy also applies.
  When Patchbay requires a person and `[approval].wait_sec` is zero,
  the Keeper stores the question in Gate and releases the turn. The
  registered owner can decide from Keeper chat, Inbox, the connector
  timeline or the TUI. The server checks the current reviewer against
  the stored Keeper and Slack owner, then rechecks the request before
  execution. A personal Keeper owner can answer that Keeper's human
  review with masked input. Ordinary Gate decisions still require a
  workspace administrator with access to the Keeper. A positive wait
  keeps live questions in supported chats. Ordinary chat approvals and
  model reviews retain their own behavior.
- Use [connector-path-reviewed](../config/patch-templates/connector-path-reviewed.toml)
  to review the outgoing text, blocks and attachment descriptions together.
  This review cannot authorize a tool. A rule on `answers_here` covers a
  tool posting to this conversation. To review the final reply, set
  `review` on the answer cable.

See the [Rack setup](guides/slack-keeper-app.ko.md#채널-요청과-승인)
and [proofs and host assumptions](../proofs/COMPOSITION.md#a-keeper-turn)
for the separate decisions at admission, approval and reply.

| Setting | Where | Notes |
|---|---|---|
| App tokens | `<base>/.masc/connectors/slack/apps/<keeper>.toml` | One file per Keeper. See below. |
| `enabled` | `[slack]` in the resolved `runtime.toml` | Boolean. A missing key means enabled. `false` opens no app. A value that is not a boolean, an unreadable file or invalid TOML is a configuration error: no app opens and the status says `config_state = invalid`. `POST /api/v1/gate/connector/slack/enabled` with `{"enabled": bool}` (Admin) writes the key and opens or closes the apps without a restart. |
| `trigger_policy` | `[slack]` in the resolved `runtime.toml` | One policy for every app. A save through the server decides the next message. See below. |
| `ping_interval_sec` | `[slack]` in the resolved `runtime.toml` | Seconds between WebSocket Pings on each app's connection, more than 0 (shipped `30.0`). When this long passes after a Ping with no frame from Slack, the app drops the connection and opens a new one. |
| `reconnect_first_wait_sec` | `[slack_socket]` in the resolved `runtime.toml` | Seconds before a connection is opened again the first time, more than 0 (shipped `1.0`). Each wait after that doubles, up to `reconnect_max_wait_sec`; a connection that says hello starts again from this. The calls tried again while an app opens (`auth.test`, `bots.info`) use the same waits. A reconnect waits a random 75% to 125% of its wait. |
| `reconnect_max_wait_sec` | `[slack_socket]` in the resolved `runtime.toml` | Seconds the longest of those waits may be, more than 0 (shipped `30.0`). A first wait longer than this makes every wait this long. A reconnect's random 75% to 125% can stretch one wait to 125% of this. |
| `download_deadline_sec` | `[slack_files]` in the resolved `runtime.toml` | Seconds all the files of one inbound message may take to be described and downloaded, more than 0 (shipped `10.0`). A file still unread then reaches the Keeper as a line that names it as not read. |
| `upload_timeout_sec` | `[slack_files]` in the resolved `runtime.toml` | Seconds each request of a file upload may take, more than 0 (shipped `10.0`). |
| `user_info_ttl_sec` | `[slack_caches]` in the resolved `runtime.toml` | Seconds a `users.info` answer is reused before it is asked again, more than 0 (shipped `3600.0`): the user's name, workspace and whether it is a bot. The name stands in for the user id (who wrote a message, whom it mentions); the workspace lets the sender check find a linked person whose message named no workspace. Each app keeps its own. |
| `user_info_failure_ttl_sec` | `[slack_caches]` in the resolved `runtime.toml` | Seconds a failed `users.info` answer is kept, more than 0 (shipped `300.0`). Until then a name in text or mentions is not asked for again. Finding a writer's workspace or whether a user who reacted is a bot asks again at once. |
| `context_max_entries` | `[slack_caches]` in the resolved `runtime.toml` | Maximum cached viewing contexts across apps, at least 1 (shipped `1024`). Entries belong to one Keeper, workspace and Slack user. The least recently used entry is evicted first. |
| `read_before_ack_sec` | `[slack_events]` in the resolved `runtime.toml` | Seconds for Slack reads before acknowledgement, above 0 and at most 3 (shipped `2.0`). Each message or reaction has one deadline. A required lookup for the writer's workspace, reaction conversation type or original message that times out requires redelivery. Display names, mentions and channel names use the time left. Cached labels remain available. A direct message or app Home uses its local label without requesting a channel name. |

The trigger policy is not an env var: `[slack].trigger_policy` in
the resolved `runtime.toml` is the only configured plane. Closed sum:
`mention_only`, `mention_or_thread`, or `all`. It names no person: each
Keeper's app has its own owner and invited guests.
A non-empty invalid value is a configuration error and no app opens.
The policy selects **candidate** messages. Sender authorization still
applies. With `mention_or_thread` a reply without a mention qualifies when
the bot opened that thread or the Keeper recorded a triggered message in it.
An eligible owner message outside that rule can become an ambient record.
DMs qualify under every policy.
The gateway accepts human messages without a subtype or with `file_share`,
`thread_broadcast` or `me_message`. It acknowledges edits, deletions, joins
and bot posts without starting a turn.

#### A Keeper's own app

Each Keeper that talks on Slack has its own Slack app and one app file:

```toml
# <base>/.masc/connectors/slack/apps/<keeper>.toml
app_id = "A..." # Written by the save route from bots.info
app_token = "xapp-..."
bot_token = "xoxb-..."
```

- The file name is the Keeper's name passed through `safe_filename`, plus
  `.toml`. Both tokens are required, non-empty strings. The save route writes
  the file `0o600` inside a `0o700` `apps/` directory. It also records the
  verified `app_id` to reserve that ID through a restart. A different ID from
  Slack closes the app. The saved ID alone never opens a socket.
- Older files with just the two tokens still load. During identification of
  these files, new assignments return `503`. A Keeper can still rotate its
  existing app's tokens or re-save its unchanged bot token. Re-saving also
  records the ID for future restarts.
- The server reads the files of the declared Keepers when it starts and when
  `[slack] enabled` turns on. A file you write by hand is read then. A file
  that names no Keeper is listed in `stray_files`. When the folder or the
  Keeper names cannot be read, `folder_error` says why and no app opens.
- A file does not start when it cannot be read or is not TOML, when a key is
  missing or empty, or when another Keeper's file holds the same app token or
  bot token. Two files that hold one token both stay closed.
- A file that starts is `verifying` until `auth.test`, `bots.info` and the
  Socket Mode `hello` show one app id, then `open`. The app closes for good
  (`closed`, with the reason) when Slack refuses an opening call in a way that
  does not pass, when the two tokens belong to different apps, when `hello`
  carries no app id, or when another Keeper claims the same verified app ID.
  All conflicting sockets close. Closed conflicts still reserve the ID, even
  when a third Keeper connects later. Remove or replace the other configurations
  and reload the intended Keeper. Reconnection must retain the same app, bot
  user and workspace. Network failures, rate limits, Slack server errors and
  Slack's transient errors are retried.
- Every event the app receives belongs to its Keeper: its direct messages, its
  mentions and the messages of the channels it is in. The Keeper writes with
  that app's bot token and no other.
- Administrators can read two different lists of channel names. Use
  `gateSlackAppChannels(keeper: …)` for a channel picker. Its `id` is a
  Slack channel ID for this app. In the stored directory returned by
  `gateConnectorNames(connector: "slack", scope: CHANNEL)`, a new `id`
  encodes the workspace and channel together as a JSON array in a string,
  for example `["T01","C01"]`. Pass `nextAfterId` unchanged as `afterId`.
  A historic bare ID has no workspace. The Keeper never uses such an entry
  to supply a missing channel name.
- `keeper_surface_post` and `keeper_surface_react` reach every channel or DM
  the app belongs to by Slack channel/DM ID (`C…`, `G…`, `D…`); Slack decides
  membership. The default `keeper_surface_read` reads the local transcript.
  With `surface: "slack"`, the `messages`, `thread` and `emojis` modes query
  Slack. Responses identify the original writers. Reading a message never
  gives its writer permission to act for the current user.
- A Keeper without an app file, or whose app is not `open`, does not reach
  Slack.

Status. `GET /api/v1/gate/connector/status?name=slack` draws Slack's status
from the Keeper apps.
`connected` is true while one open app's socket is connected. `available` is
true when the connector is enabled, no startup error is recorded and at least
one app is open. `workspace_ids` lists the open apps' workspaces. `slack_apps`
carries one row per app file (`keeper_name`, `phase` `verifying` / `open` /
`closed` / `refused`, `connected`, `gateway_state`, bot user and name,
workspace id and name, `error`, `granted_scopes`), with `stray_files` and
`folder_error`. GraphQL has the same rows in `GateConnectorGateway.slackApps`.

**Saving and removing an app (Admin):**

- `GET /api/v1/gate/connector/slack/apps` returns
  `{"orphan_apps":[{"keeper_name":"ghost","file_name":"ghost.toml"}]}`
  for app files without a declared Keeper. Only recognizable regular files
  with a canonical Keeper name are eligible for removal. Other stray files
  remain visible in the connector status.
- `POST /api/v1/gate/connector/slack/apps` with the strict JSON body
  `{ "keeper_name", "app_token", "bot_token" }` saves or replaces a Keeper's
  app. It answers `503` while app discovery runs at startup, after a startup
  error, or while `[slack]` is off or invalid. It answers `400` for an unknown
  field or a token without its prefix (`xapp-` / `xoxb-`), `404` for an
  unknown Keeper and `409` (`slack_app_already_assigned` with `keeper_name`)
  for a duplicate token or a known ID of another Keeper's app. The save
  checks [auth.test](https://docs.slack.dev/reference/methods/auth.test/),
  [bots.info](https://docs.slack.dev/reference/methods/bots.info/),
  [users.info](https://docs.slack.dev/reference/methods/users.info/) for a
  best-effort display name, and
  [apps.connections.open](https://docs.slack.dev/reference/methods/apps.connections.open/)
  in that order. A refusal during a required check returns `400`. No answer, a rate limit or
  unusable metadata returns `503`. These preflight errors leave the previous
  app in place. A successful save writes the private file atomically and
  reloads the gateway. Its first connection consumes the URL obtained at
  save time once. Each reconnect requests a new URL. On `200` the status
  snapshot includes `"slack_app_change":{"keeper_name":"sol","result":"saved"}`
  for the Keeper that was updated. A supervisor that has yet to start may
  only have the app in memory. A matching Socket Mode `hello` still has to
  open the app. If the supervisor has stopped after a save, `503` reports
  that the file was written but the live gateway could not start.
- `DELETE /api/v1/gate/connector/slack/apps` with the strict JSON body
  `{ "keeper_name" }` (or the query `?keeper=<name>`) removes the file, stops
  the Keeper's Socket Mode fiber and drops its app. The Keeper no longer
  reaches Slack. It answers `503` while app discovery runs at startup, `404`
  for an unknown Keeper and `200` with the token-free Slack status JSON.
  To remove a listed orphan, send `{"keeper_name":"ghost","orphan_only":true}`.
  The server checks the Keeper again before deletion. A restored Keeper or
  a lifecycle change in progress returns `409`, and a missing file returns
  `404`. A successful removal releases its app ID and clears the stale warning.
  The `slack_app_change` in a `200` reply names the Keeper and reports
  `removed` for an app file that was deleted, `file_absent` when the Keeper's
  file was already missing, or `orphan_removed` for an orphan file that was
  deleted. Ordinary status reads and unsuccessful writes omit this field.
  After an interruption, read the list of apps again before deciding whether
  to repeat the write.
- Tokens never appear in a response, an error or a log line. A saved file is
  added to every Keeper's secret redaction list.
- In the Dashboard an Admin saves, replaces or removes a Keeper's app on that
  Keeper's config tab (`#/keepers/<keeper>/config?section=slack-bot`).

Slack-specific setup, once for each Keeper's app (`features.agent_view`):

1. In [Slack apps](https://api.slack.com/apps), choose **Create New App → From a manifest**.
   Use `features.agent_view`. Slack's [agent migration notice](https://docs.slack.dev/changelog/2026/08/20/agent-updates/)
   schedules `assistant_view` deprecation for February 2027.
   - `features.agent_view`: `agent_description` and up to 4 `suggested_prompts`.
   - `features.app_home`: `messages_tab_enabled: true`,
     `messages_tab_read_only_enabled: false`, `agent_tasks_enabled: true`
     (enables Slack's native `agent_view` Tasks tab).
2. **Socket Mode** → enable → generate App-Level Token with `connections:write` → `xapp-…`.
3. **OAuth & Permissions** → Bot Token Scopes. The Keeper template includes
   `assistant:write`, `chat:write`, `app_mentions:read`, `im:history` and
   `users:read` for Agent View, replies, direct mentions, bot DMs and bot
   verification. Choose any additional features before installing the app
   and taking its `xoxb-…` token. Copying the template leaves existing apps
   unchanged. See the [setup guide](guides/slack-keeper-app.ko.md#템플릿-권한-고르기).
   The optional features selected initially use `im:read`, `channels:history`,
   `files:read`, `files:write` and `reactions:write`. All others start off.
   The dashboard flags only missing required scopes when Slack reports
   the token's grants. The gateway uses those same grants at app open to
   choose public (`channels:read`) and private (`groups:read`) channel lists
   and the user group list independently. An unknown grant skips those scans.
   The `im:read` and `mpim:read` scopes provide DM and group DM metadata.
   Omit `chat:write.public` unless the bot should post to public channels it
   was not invited to. Add `im:write` only if the Keeper should open new DMs.
   With `reactions:read` and the `reaction_added` bot event, the
   registered owner's emoji on a message the Keeper wrote starts a turn in that
   message's thread, except under `trigger_policy = "mention_only"`, and one
   on any other message is only counted.
   `reactions:write` lets the gateway add 👀 after the Keeper's queue accepts a
   message and lets `keeper_surface_react` call `reactions.add`. As the turn
   runs, ⏳ replaces 👀, and the end leaves one of ✅ (answered), ❌ (failed)
   or ⏹️ (stopped, or taken off the queue). A refused reaction is logged and
   counted as `turn_state_reaction_error`; the message stays accepted and
   the turn runs.
   `emoji:read` lets `keeper_surface_read` with `mode='emojis'` list the
   emoji the workspace added. An app installed without it answers that read
   with `missing_scope`; nothing else needs it.
   `usergroups:read` lets the gateway read the workspace's user groups when
   the app opens, so a group mention reads as `@handle`. The handles are
   shared by the apps of one base path: a group that none of them has read
   stays as Slack wrote it. A user group mention alone does not count as a
   direct mention of the bot.
   `users:read` lets the gateway call `bots.info` (app ID verification) and
   `users.info` (`Slack_user_directory`), which gives the name people see
   for the app when it opens, names a writer and says whether whoever reacted is a person and from which
   workspace. The `files:read` scope
   authorizes reading files on admitted messages, and `files:write`
   authorizes uploading outbound media and files via Slack's external upload API.
4. **Event Subscriptions** → enable `app_mention`, `message.im`,
   `agent_session_stopped`, `app_home_opened`, `app_context_changed` and
   `agent_session_title_changed`. The template pairs optional scopes with
   the events they authorize. For ambient messages and joined-thread replies
   select `channels:history` with `message.channels` for public channels,
   `groups:history` with `message.groups` for private channels, or
   `mpim:history` with [`message.mpim`](https://docs.slack.dev/reference/events/message.mpim/)
   for group DMs. Group DMs follow the channel trigger policy.
   Choose `reactions:read` for `reaction_added`.
5. **Interactivity & Shortcuts** → enable. Over Socket Mode no request URL is
   needed. Ratings, answers to questions and approval decisions arrive in
   [`block_actions`](https://docs.slack.dev/reference/interaction-payloads/block_actions-payload/)
   envelopes.

A Slack turn marks its reply's agent session `processing` with
`agents.sessions.setStatus` (scope `chat:write`) when it starts, `suspended`
while paused for operator tool approval (`Tool_approval_requested`, returning
to `processing` on `Tool_approval_settled`), and `active` when it finishes,
errors, or is interrupted. The first `processing` request for a root DM can
include a title derived from the redacted prompt. The [initial title](https://docs.slack.dev/reference/methods/agents.sessions.setStatus/)
and [renames](https://docs.slack.dev/reference/methods/agents.sessions.rename/)
share the 200-character limit. Only generated titles are shortened.

For thread sessions, `keeper_surface_slack_session` can rename a session or
request `closed`. Each live turn belongs to one Keeper, verified app,
installation workspace, channel and thread. A confirmed close retires the
status writers already attached to that thread. A later turn can set its own
status. Even a replacement [stream stop](https://docs.slack.dev/reference/methods/chat.stopStream/)
from an older turn preserves the last acknowledged status. This ordering is
local to the process. Slack can reset a stream to `active` on [expiry](https://docs.slack.dev/ai/agent-sessions/).
Closing a session leaves the underlying work running. A turn that could
not register while the app was being verified runs without session updates
and streams. Ordinary replies and uploads still need a live authorization
check on the original thread. An interrupted adapter can stop a stream
queued behind another status call until its discard request goes on the wire.

`app_context_changed` and `app_home_opened` update viewing context for a
verified owner. Missing workspace or actor data cannot populate the cache.
Empty context clears that account's entry. A DM can use its own inline
context or its sender's cached context. The queued operation retains its
original context on replay. These events and `agent_session_title_changed`
start no turn. The starters on the Messages tab are the manifest's
`suggested_prompts`; the server sets none.

A processing `agent_view` session has a stop button. For
[`agent_session_stopped`](https://docs.slack.dev/reference/events/agent_session_stopped/),
MASC checks `event.user`, the envelope workspace and the current app. The
registered owner can stop only their own messages in that workspace,
channel and thread, up to Slack's `event_ts`. The server cancels queued
requests before interrupting the running one, checking access again for
each change. A shared execution stops only if every member qualifies.
An unknown sender or a later request preserves the whole batch. If an
interrupted execution goes back to the queue, the owner checks it again
before admitting another turn. A stopped turn restores `active`.

#### Streaming and final replies

Slack uses the [same preview interval](#discord-messages-files-and-controls)
as Discord. The upload deadline is independent of preview pacing.

For a thread with a known recipient the adapter opens
[`chat.startStream`](https://docs.slack.dev/reference/methods/chat.startStream/),
groups completed text and task updates in
[`chat.appendStream`](https://docs.slack.dev/reference/methods/chat.appendStream/)
and settles the selected response via
[`chat.stopStream`](https://docs.slack.dev/reference/methods/chat.stopStream/).
A tool call, a replacement response or a failed provider attempt retires
the previous preview. An accepted prefix needs only the remaining text.
Oversized replies continue in the same thread. Progress cards can show a
tool name and state. Arguments and raw results stay out of those cards.

With no stream recipient or thread, the adapter posts a regular message.
It honors Slack's rate-limit wait, rechecks access before a retry and records
a failed cleanup separately. A send that may have succeeded requires checking
the original message before repeating it.

#### Decisions and approvals

For one supported `masc_ask` from an operator Keeper, MASC draws buttons,
a static select or a multi-select with a separate submit button. Answering
requires the registered owner, the same installation, bot, recorded message,
channel and thread, and choices in the saved question. Acknowledging a
button press leaves the question open until the answer is recorded. MASC
rechecks authority inside queue admission. Unsupported questions remain
available on the dashboard. A Keeper's custom blocks cannot use the reserved
question or approval action IDs. See the [Slack skill](../skills/slack-keeper/SKILL.md).

**Tool approval** is a separate decision. Only the registered owner's DM with
an operator Keeper can show an interactive approval prompt. The `suspended`
session can return to `processing` after settlement. The current installation,
operator authority, actor, channel and registered message coordinates must
still match when the button is pressed. A channel, a guest conversation or
a personal Keeper cannot grant approval through Slack. Use the Dashboard
or TUI. Changing `trigger_policy` never delegates approval.

#### Incoming and outgoing files

The operation records file identities. The turn asks
[`files.info`](https://docs.slack.dev/reference/methods/files.info/) for
current details, including for Slack Connect events carrying only an ID.
Slack private download URLs are transient. The adapter uses the Keeper's
bot token, a shared message deadline and HTTPS Slack-host checks. A failed
file read retains the message with a reason. Image, document, audio and
video budgets are separate. Slack HEIC and HEIF inputs use Slack's preview.
A stored video reference does not establish that a model watched the video.

With `files:write`, MASC obtains an
[external upload URL](https://docs.slack.dev/reference/methods/files.getUploadURLExternal/),
sends the binary content and calls
[`files.completeUploadExternal`](https://docs.slack.dev/reference/methods/files.completeUploadExternal/).
The final request can include at most one of `blocks` and `initial_comment`.
Automatic media uploads can omit both. Each step checks current authority.
MASC groups generated files in first-appearance order within one reply's
byte budget. Each group uses one completion request subject to
`Slack_rest_client.max_files_per_upload`. An explicit approved post remains
one request for its entire file list. Both paths apply the Keeper's masking
policy to upload names. Automatic captions use the policy at settlement.

A reservation or binary transfer alone cannot publish to the channel.
Confirmation requires every reserved file ID exactly once. A lost completion
response leaves the share unconfirmed. Never replay a whole group on that
basis. Check the thread for delivered files and resolve only verified gaps.
A media-only reply needs all its groups. The text of an ordinary answer has
its own delivery result even if an additional upload failed.

#### Ratings

The last part of a streamed answer can carry `feedback_buttons`. The socket
acknowledges a press before the owner lookup. MASC counts a rating only
when the named Keeper owns the receiving app, the app is still current and
the registered owner pressed the button in the installation's workspace.
Each accepted press contributes one `masc_slack_feedback_total{keeper, rating}`
sample and one log entry. No turn starts.

### Telegram (native long polling)

Modules: `lib/server/server_telegram_in_process_gateway.ml`,
`lib/gate/channel_gate_telegram_state.ml`, `lib/gate/telegram_poll_custody.ml`,
`lib/keeper/keeper_chat_telegram.ml` and `lib/keeper/keeper_telegram_render.ml`.

| Setting | Resolution | Default |
|---|---|---|
| Bot credential | `TELEGRAM_BOT_TOKEN` | required |
| Bindings | fixed path under the base path | `.masc/connectors/telegram/bindings.json` |
| Binding audit | fixed path under the base path | `.masc/connectors/telegram/binding_audit.jsonl` |

1. Obtain a bot token from [@BotFather](https://t.me/BotFather).
2. Set `TELEGRAM_BOT_TOKEN` in the server environment or runtime.toml and restart
   MASC. Set group privacy according to which messages the bot should receive.
3. Bind the numeric chat ID to a Keeper through the dashboard. Group chat IDs
   can be negative. Unreadable binding state refuses acknowledgment.

The authenticated bot ID owns its cursor under
`<base-path>/.masc/connectors/telegram/<bot-id>/cursor.json`. The cursor advances
only after durable Keeper acceptance or an explicit ignored-message decision.
The native continuation retains chat, forum/direct-message topic, reply and
user coordinates. Terminal delivery renders the exact persisted assistant turn
as balanced Telegram HTML chunks. Private/local media references and binary
attachments without a public reference remain explicit delivery failures;
partial sends record successful message IDs and do not imply automatic resume.

## Dashboard and backend

Connection state comes from GraphQL `gateConnectors`. Keeper bindings of
Discord, Telegram and iMessage use `POST /api/v1/gate/connector/bind?name=<id>`
and `POST /api/v1/gate/connector/unbind?name=<id>`. Slack has no bindings: a
Keeper's own Slack app is saved with `POST /api/v1/gate/connector/slack/apps`
and removed with `DELETE /api/v1/gate/connector/slack/apps` (Admin), without a
restart. Configuration panels provide credential/permission instructions.
Gateways start with the server, and a Keeper's Slack app can be added,
replaced or removed while it runs. Connection configuration and actual remote
connectivity are separate observations.

### Delivery status and the connector timeline

The turn journal carries typed failure information. External readers get
the actionable result. Provider labels, raw tool arguments, private reasoning,
exception text and machine paths are excluded from terminal notices.
The operation records the public `issue` with its failure, including every
member of a shared execution. A restart can then restore a missing journal
entry without interpreting a provider error or an earlier turn. `failure_kind`
still describes the operation. `failure_detail` on the public API and the
run's final message include the advice associated with `issue`. If a native
call has an unknown outcome, check the result before retrying. A confirmed
action keeps its warning against repetition.
See `lib/core/connector_notice.ml`, `lib/keeper/keeper_chat_notice.ml` and
`proofs/connector/ConnectorLaws.v`.

**Storage and rollback.** Keep a consistent backup of each Keeper's
`chat-operations.sqlite3` before upgrading. New stores include the nullable
`failure_issue` column. An existing v3 store acquires it when the first
classified failure commits. Opening or inspecting a store leaves the layout
unchanged. A rolled-back write also rolls back the column addition. An
executable that only accepts the original table definition will refuse the
extended store. Use an executable that understands the column for recovery.
Restoring an older backup can lose subsequent operations and their receipts.

For Slack, also preserve the late approval journal in
`.masc/gate/late-approval.log.jsonl`. Entries can include the original
`slack_owner_fingerprint`. An older server cannot read these entries.
Keep the journal and server versions together. Removing the field would
discard the evidence needed to check an approval.

| Evidence | What to do |
|---|---|
| Another attempt is still running | Wait for the selected answer. An intermediate failure is not a final response. |
| `timeout`, `busy`, `unavailable`, `interrupted` | Check the terminal state and the action record before submitting another request. |
| `context_full` | Summarize the required context in a new conversation. |
| `input_limit` | Divide the input or attachments. |
| `effect_committed` | An action completed. Inspect the result and avoid repeating it. |
| `check_effect` or partial delivery | Check the provider conversation and receipt. An unconfirmed outcome cannot prove that no effect occurred. |

The timeline reconstructs each visible message from its original record.
Thread and conversation identifiers group related messages. The table,
chart and media data are read again for the visible scope. Missing or
conflicting coordinates cannot borrow another conversation's content.
Media is exposed only through verified references. Stored action payloads
are never rendered as live controls.

#### Receipts of one period

`GET /api/v1/external-activity` and `GET /api/v1/external-activity/mine`
accept `from` and `until` in Unix seconds, `from` inclusive and `until`
exclusive. Pages inside the period continue with `before` as usual. A
cursor from a later page is valid here. `until` needs `from`, and neither
goes with `from_id`.

`/api/v1/external-activity/counts` and `/api/v1/external-activity/mine/counts`
take the same parameters, with `from` and `until` both required and at
most two days apart. They answer how many
receipts older than `before` arrived in each five minutes, by Keeper,
service, kind and state, without the receipts. The folded timeline adds
these to the receipts it already holds.

#### File delivery on replies and approved posts

Within the reader's workspace or personal scope, `GET /api/v1/external-activity/latest`
or `GET /api/v1/external-activity/mine/latest` returns the newest receipt for
each combination of service, kind and message state. Settings selects the
latest inbound message, ambient observation (if any), confirmed outbound
message and problem for each service from those receipts.

A confirmed message with missing or unconfirmed files can fill both the
outbound and problem slots. In that case both links open the same timeline
entry in the selected scope. A newer receipt with the same service, kind
and message state replaces it in the summary. The timeline retains the
older file outcomes.

Slack and Discord replies, approved file posts and Discord operator replies
can include `uploads`, an ordered list of file groups. The reader must have access to the activity, even if that row has
no answer text. Older receipts omit the field. Absence carries no count
or conclusion about delivery. If a stored group cannot be read, the row
omits the entire list and includes `"uploads_unreadable": true`. This flag
describes the record, so the original message state remains unchanged.
The following Slack example shows two files
that arrived and one supplementary file awaiting confirmation.

```json
{
  "state": "confirmed",
  "uploads": [
    { "count": 2, "required": false, "state": "confirmed", "remote_ids": ["F123", "F456"] },
    { "count": 1, "required": false, "state": "unconfirmed" }
  ]
}
```

Each `count` is the number of files in the group. A group marked
`required` carries part of the answer, such as the only copy of a table.
A Discord table can put its rows in a required attachment. A rejected
file can be replaced by the original rows. If the upload might have
succeeded, MASC leaves the answer unconfirmed and never repeats the rows.
After all text, including any fallback rows, has arrived, an unreviewed
reply can explain a missing file. File-only replies have no text to wait
for. A withdrawn delivery or a reviewed reply gets no extra notice.

A supplementary group can fail while the answer succeeds. For a confirmed
group, `remote_ids` may contain a Slack file ID per file or one Discord
message ID for the entire group. The field is absent if the service did
not return usable IDs. `not_sent` means that no request shared this group.
Check `unconfirmed` groups at the destination before resending anything.
Opening the details displays IDs as text and performs no provider request.
Pruning the original activity removes the file receipts in the same operation.

For an approved post, a successful text prefix says nothing about the
multipart request that follows. Only the file-bearing request supplies
the upload result. This also applies to Discord voice clips. The count
includes all files sent, even when a spoiler hides a file on the timeline.
The receipt carries only the Discord message ID. A replay of an operator
reply reuses the recorded result without fetching or publishing the files again.

### Reading a long Slack or Discord message

The timeline holds a masked preview and the reference to the original record.
Both the preview and the full text hide HTTP query strings and fragments.
In plain text, words touching the end of such a URL can be hidden with it.
Leave a space after the URL to keep the following words visible.

On **원문 전체 보기** the dashboard reads `GET /api/v1/external-activity?message_for=<activity-id>`
or the personal `/api/v1/external-activity/mine` with the same query. Use the
activity ID, never a provider message ID. This selector takes no pagination
or other filter. The current session must be able to read that Keeper's private
record. The server checks the original scope and principal again.

The response is a single `masc.external_activity.v1` page with `next: null`.
A shown message contains its complete masked text, including line breaks,
with `truncated: false` and no duplicated media, file list or blocks. Deletion
leaves `missing`. Inconsistent origin coordinates yield `withheld`. An absent
or unreadable source can leave the row without a message. A nonexistent,
unreadable or non-chat activity ID yields the same invalid cursor response.
Closing and reopening the panel triggers a fresh read.
