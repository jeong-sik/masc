# Connector Config Schema (SSOT)

Discord, iMessage, Slack and Telegram run inside the MASC server. Credentials
and paths use each connector's documented configuration reader. Discord and
Slack credentials come from the server process environment. Telegram first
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

| Env var | Required | Notes |
|---|---|---|
| `DISCORD_BOT_TOKEN` | **yes** | Developer Portal → Bot → Reset Token. Read at every `send_message` call, so token rotation does not require a server restart. If unset the gateway logs a warning and skips startup; the rest of the server boots normally. |

The trigger policy is not an env var. Which inbound messages start a turn is a
stance the operator writes down, so it is read from `[discord].trigger_policy`
in the resolved `runtime.toml` and nowhere else. Resolution is the
`discord.trigger_policy` runtime param > `[discord].trigger_policy` > default
(`mention_or_thread`). Closed sum: `mention_only`, `mention_or_thread`,
`user_only:<discord_user_id>`, or `all`. A non-empty invalid value is a typed
configuration error and the Discord gateway does not start; it is never coerced
to a fallback policy.

A missing `runtime.toml`, a missing `[discord].trigger_policy`, or a blank
value are three ways of saying unset and yield the default.

The runtime param sits above both file planes and is where an operator changes
the policy without a restart: the gateway client reads it before every step, so
a change decides the next inbound message. `POST /api/v1/runtime/params/set`
writes it. Clearing the override returns to whatever env
and `runtime.toml` resolved to at startup, not to the hardcoded baseline.
Changes persist in `.masc/runtime_params.json` and are recorded in
`.masc/param_audit.jsonl`.

The connector status JSON reads the runtime param again on every read
(`Channel_gate_discord_state.status_json`), including while the gateway is
disconnected, so the screen follows a param change without a second copy of the
policy.

Slack's `[slack].trigger_policy` and its `slack.trigger_policy` param work the
same way, through the same shared resolution (`Connector_trigger_policy`).

Channel→keeper bindings: `Channel_gate_discord_state.bind` / `unbind` write to
`.masc/connectors/discord/bindings.json` under the base path. The dashboard mutates bindings through the
HTTP routes `/api/v1/gate/connector/bind?name=discord` and
`/api/v1/gate/connector/unbind?name=discord`, which remain functional.

The Discord file is an array of rows. Slack, Telegram and iMessage keep their
channel → keeper object.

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

HTTP. Every connector takes `{"channel_id", "keeper_name"}`. Discord also takes
`target_kind` (`channel` or `server`) with `target_id` in place of
`channel_id`, and the row's `trigger` and `unmentioned`; both are optional and
default to inheriting the policy and `passive`. Binding a channel or server again
replaces its row, stance included. `unbind` takes `channel_id` or
`target_kind` with `target_id`, and `keeper_name` to remove the row only while
that Keeper owns it. Another connector given `target_kind`, `target_id`,
`trigger` or `unmentioned` answers 400.

Status. `configured_bindings` is the channel rows every connector reports.
Discord's status also has `configured_targets`: every row, channel and server,
as `{target_kind, target_id, keeper_name, trigger, unmentioned}` with `trigger`
null when the row inherits the policy.

Discord-specific setup (cannot be driven from dashboard — operator must do):

1. https://discord.com/developers/applications → New Application.
2. Bot tab → Reset Token → paste into shell env as `DISCORD_BOT_TOKEN`.
3. Bot tab → enable **Message Content Intent** (required for `GUILD_MESSAGES`/`MESSAGE_CONTENT` intents). Enable **Server Members Intent** too: Discord requires the `GUILD_MEMBERS` privileged intent for List Guild Members. MASC calls it to refresh member names, and for `keeper_surface_read` `mode=members` without a `query`; without the intent Discord refuses both.
4. OAuth2 URL Generator → `bot` scope, permissions: Send Messages, Send Messages in Threads, Embed Links, Attach Files, Read Message History, Add Reactions → invite. Without Attach Files, a post that carries files is refused by Discord.
   When a Keeper's queue takes a message, MASC marks that message with 👀 and posts no receipt text. The mark needs Read Message History and Add Reactions. If Discord refuses it, the message gets no mark: the server logs the refusal and counts it as `receipt_reaction_error`. The Keeper's turn is queued either way. If a bot was invited without these two permissions, grant them to its role in the server or in the channel's permissions.
5. Restart the server so the new token is picked up at the next gateway connect.

### Discord image input

For a Discord message that starts a Keeper turn, MASC records the original
message and image attachment IDs. At execution it checks the current channel
binding, reads that message from Discord, and downloads its matching image.
The bot needs permission to read the channel and its message history. The
existing Keeper image budget limits the total downloaded bytes per turn.
Successful images appear on the accepted user row and go through the normal
Keeper image input path. If an image is unavailable, the turn keeps the
message and records the reason on that row. When the same turn resumes, it
uses the retained attachment from that row.

### Discord file output

A Keeper attaches files to a Discord post with `keeper_surface_post`'s
`attachment_ids`: canonical attachment ids (`att_<64 hex>`), such as the
`attachment_id` that `keeper_generate_image` returns. The list is part of the
approved input. Before approval MASC checks that each id is in the attachment
store; after approval it reads the bytes and uploads them in one
`multipart/form-data` Create Message request, under the stored file name (or
the digest and the extension the bytes prove). When the text needs more than
one Discord message, the files ride on the last one. Discord shows images
inline and plays audio in place; MIDI, PDF and other files appear as
downloads. The per-file size limit depends on the server's boost tier, so
Discord decides it: an oversized file comes back as a send failure.

With `as_voice_message = true` and one audio id, such as the `attachment_id`
`keeper_voice_speak` returns, the post becomes a Discord voice message: a
playable waveform. Discord allows no text on a voice message, so the text goes
first as its own message. After approval MASC transcodes the audio with
`ffmpeg` (which must be on the server's `PATH`) to mono 48 kHz Opus in Ogg, as
Discord's clients send, and computes the waveform from it. MP3, WAV, Ogg, M4A
and WebM are accepted; MIDI holds notes, not sound, so it is refused before
approval and goes out as a file instead.

A Keeper that writes music in alphaTex makes these files with
`keeper_music_render`: a PNG of the score (staff and tab), a `.mid` and, on
request, WAV audio, each returned as an `attachment_id`. A render whose
files pass the attachment store's limits (20 MiB a file, and 20 MiB of a
Keeper's temporary attachments together) is refused with nothing stored,
before the server reads the files. WAV grows with the music, so the tool
passes the largest WAV the store could keep (the smaller of the per-file
limit and the Keeper's temporary budget) to `masc-alphatex`, which stops
writing at it and removes the partial file. The tool runs the server
host's `masc-alphatex`, so an operator installs or updates it with
`scripts/install-alphatex.sh`; without it the tool reports a missing
dependency.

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
| `MASC_IMESSAGE_SELF_CHAT_GUID` | no | The note-to-self chat to answer in. Left unset, the connector resolves it from chat.db and keeps looking on every poll, because that conversation may not exist yet when the server boots. |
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

`GET /api/v1/gate/connectors` reports these fields:

| Field | Healthy |
|---|---|
| `chat_db_readable` | `true` — the grant is in place |
| `poll_state` | `polling` |
| `connected` | `true` |
| `cursor_rowid` | rising as messages arrive |
| `self_chat_guid` | redacted but non-empty, in `self-chat` mode |
| `runtime_bindings_count` | at least 1 |
| `error` | empty |

This connector never reports `stale`. Liveness is a value the poll fiber
publishes.

### Slack (in-process gateway)

The Slack connector runs **inside the server process** over **Socket Mode** —
no public endpoint and no OAuth callback. Modules:
`lib/server/server_slack_in_process_gateway.{ml,mli}` plus the gate-state
module `lib/gate/channel_gate_slack_state.{ml,mli}`; env reads live in
`lib/config/env_config_slack.{ml,mli}`.

| Env var | Required | Notes |
|---|---|---|
| `SLACK_APP_TOKEN` | **shared app** | `xapp-…` app-level token for `apps.connections.open` on the shared app. Optional on a per-Keeper-app-only server (`.masc/connectors/slack/apps/<keeper>.toml`); if neither the shared app nor any Keeper app starts, the gateway stays offline while the rest of the server boots normally. |
| `SLACK_BOT_TOKEN` | **shared app** | `xoxb-…` bot token for outbound Web API calls on the shared app. Read at call time, so rotation does not require a restart. If `SLACK_APP_TOKEN` is set without `SLACK_BOT_TOKEN`, the shared app connects but every shared reply fails (`refused`). Optional on a per-Keeper-app-only server. |

The Slack trigger policy is not an env var either: `[slack].trigger_policy` in
the resolved `runtime.toml` is the only configured plane. Closed sum:
`mention_only`, `mention_or_thread`, `user_only:<slack_user_id>`, or `all`.
The policy decides channel messages. Under `mention_or_thread` a person's
thread reply that does not mention the app starts a turn only in a thread the
Keeper joined: the app's bot opened it, or the Keeper's attention log has a
`triggered` row in it. Any other thread reply is ambient, which still wakes the
Keeper. A direct message to the app
(`channel_type: im`) from a person starts a turn under every policy except
`user_only:<slack_user_id>`, which still admits only that person. A `message`
event starts nothing unless a person wrote it: no `subtype`, `file_share`,
`thread_broadcast` or `me_message`. Edits, deletions, joins and bot posts are
acknowledged and ignored.

Channel→keeper bindings: `Channel_gate_slack_state.bind` / `unbind` write to
`.masc/connectors/slack/bindings.json` under the base path, mutated through
`/api/v1/gate/connector/bind?name=slack` and `/unbind?name=slack`.

Direct-message binding: every person's direct message with the app is its own
channel, so one row in `.masc/connectors/slack/direct_messages.json` gives all
of a workspace's direct messages to one Keeper. The file is an array of
`{"team_id":"T…","keeper_name":"…"}` rows, at most one per workspace, with no
other field. `team_id` is the workspace the Events API wrapper names
(`payload.team_id`). A message finds its Keeper by its channel's own row
first; only a direct message no channel row names falls to the workspace row.
The channel bindings file keeps its format. Binding changes to either file are
written to the same `binding_audit.jsonl`. The bind route writes the row with
`{"target_kind":"direct_messages","target_id":"T…","keeper_name":"…"}`, and
`unbind` takes the same `target_kind` and `target_id`, with `keeper_name` to
refuse a row another Keeper now owns. `{"target_kind":"channel","target_id":"C…"}`
is the same as `{"channel_id":"C…"}`. Slack refuses `trigger` and
`unmentioned`. The connector status lists the rows as
`configured_direct_messages`, or names the file's read error in
`direct_messages_error`; `workspace_id` is the workspace the app last saw. In
GraphQL the row is a target of kind `DIRECT_MESSAGES` whose id is the team id.

Slack supports two app modes, which can run side by side (each Keeper uses one
or the other):

1. **Shared app (`SLACK_APP_TOKEN` + `SLACK_BOT_TOKEN`)**: one Slack app routed
   to Keepers through channel bindings (`bindings.json`) and workspace DM
   bindings (`direct_messages.json`). Manage bindings in the Dashboard at
   **Observability → Tools · 도구와 연동 → Gate 커넥터**
   (`#/observability/tools?section=connectors`).
2. **Per-Keeper dedicated app (`.masc/connectors/slack/apps/<keeper>.toml`)**:
   one Slack app per Keeper (`0o600` file inside a `0o700` `apps/` directory),
   loaded at server startup and live hot-reloaded without restarting the server:

```toml
app_token = "xapp-..."
bot_token = "xoxb-..."
```

   Every event the Keeper's own app receives goes straight to that Keeper with
   no binding row. Remove any shared-app binding row pointing at that Keeper
   before switching to a dedicated app (remaining rows keep a startup file in
   `rows_remain`, `POST /api/v1/gate/connector/slack/apps` refuses `409 Conflict`
   unless `unbind_shared: true` is passed, and
   `POST /api/v1/gate/connector/bind?name=slack` refuses `409 Conflict` for an
   `Own_app` Keeper). `keeper_surface_post` and `keeper_surface_react` reach
   every channel or DM the app belongs to by Slack channel/DM ID (`C…`, `G…`,
   `D…`), while `keeper_surface_read` with `surface: "slack"` reads the
   Keeper's persisted local Slack transcript without requiring a shared
   binding row; its `mode` `thread` and `emojis` ask Slack instead. A
   Keeper-app-only server with no `SLACK_APP_TOKEN`/`SLACK_BOT_TOKEN` still
   reports `available: true` once at least one Keeper app opens, and per-app
   status rows appear in `GET /api/v1/gate/connectors` (`slack_apps`), GraphQL
   (`GateConnectorGateway.slackApps`), and the Dashboard's Gate 커넥터 card and
   Keeper marks.

   **Dashboard live hot-reload CRUD (Admin session required):**
   - `POST /api/v1/gate/connector/slack/apps` with strict JSON body
     `{ "keeper_name", "app_token", "bot_token", "unbind_shared"? }`:
     validates Keeper existence (`404`), token prefixes (`xapp-` / `xoxb-`, `400`),
     duplicate tokens against the shared app env or another Keeper's app (`409`),
     and remaining shared channel/DM bindings (`409` listing `remaining_channels`
     and `remaining_direct_messages` unless `unbind_shared: true`, which atomically
     unbinds them with audit log entries first). Atomically writes the `0o600`
     TOML file (immediately picked up by `Keeper_secret_redaction` so tokens are
     redacted from Keeper outputs), cancels any previous Socket Mode fiber for
     that Keeper, updates `Slack_apps`, and forks a new supervised gateway fiber
     immediately with zero server restart. Returns `200 OK` with token-free
     Slack status JSON (tokens are never echoed in responses, errors, or logs).
   - `DELETE /api/v1/gate/connector/slack/apps` with strict JSON body
     `{ "keeper_name" }` (or query `?keeper=<name>`): validates Keeper existence
     (`404`), removes the TOML file, cancels the Keeper's running Socket Mode
     fiber, and removes its `Slack_apps` entry so the Keeper returns to
     shared-app routing immediately without restarting the server. Returns
     `200 OK` with token-free Slack status JSON.
   - In the Dashboard (**Observability → Tools · 도구와 연동 → Gate 커넥터**),
     Admin sessions see the inline **전용 앱 추가 / 토큰 교체** form (password-masked
     token inputs cleared on submit, optional `기존 공유 바인딩 자동 해제` toggle)
     and per-row **토큰 교체** / **제거** (with inline confirmation) controls;
     non-admin sessions see read-only status only.

Slack-specific setup (`features.agent_view`):

1. https://api.slack.com/apps → **Create New App → From a manifest** (use
   `features.agent_view`, not deprecated `assistant_view`):
   - `features.agent_view`: `agent_description` and up to 4 `suggested_prompts`.
   - `features.app_home`: `messages_tab_enabled: true`,
     `messages_tab_read_only_enabled: false`, `agent_tasks_enabled: true`
     (enables Slack's native `agent_view` Tasks tab).
2. **Socket Mode** → enable → generate App-Level Token with `connections:write` → `xapp-…`.
3. **OAuth & Permissions** → Bot Token Scopes: `assistant:write`, `chat:write`,
   `app_mentions:read`, `im:history`, `im:read`, `channels:history`,
   `channels:read`, `groups:history`, `groups:read`, `mpim:history`,
   `mpim:read`, `reactions:read`,
   `reactions:write`, `emoji:read`, `users:read`, `files:read`, `files:write` → install →
   `xoxb-…`. Omit `chat:write.public` unless the bot should post to public
   channels it was not invited to; add `im:write` only if the Keeper should open
   new DMs. `reactions:read` authorizes the `reaction_added` bot event: a
   person's emoji on a message the Keeper wrote starts a turn in that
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
   `users:read` lets the gateway call `bots.info` (app ID verification for
   per-Keeper apps) and `users.info` (`Slack_user_directory`), which names a
   writer and says whether whoever reacted is a person and from which
   workspace, `files:read`
   authorizes downloading inbound Slack image attachments, and `files:write`
   authorizes uploading outbound media and files via Slack's external upload API.
4. **Event Subscriptions** → enable → subscribe bot events: `app_mention`,
   `message.im`, `message.channels`, `message.groups`, `message.mpim`,
   `reaction_added`,
   `agent_session_stopped`, `app_home_opened`, `app_context_changed`,
   `agent_session_title_changed`. (`message.channels` and `message.groups` are
   required for joined-thread replies and ambient channel messages.
   `message.mpim` carries group DM messages, which follow the same policy as a
   channel's.)
5. **Interactivity & Shortcuts** → enable. Over Socket Mode no request URL is
   needed. Both feedback button clicks and interactive tool-approval Approve /
   Deny button clicks arrive as `interactive` (`block_actions`) envelopes.

A Slack turn marks its reply's agent session `processing` with
`agents.sessions.setStatus` (scope `chat:write`) when it starts, `suspended`
while paused for operator tool approval (`Tool_approval_requested`, returning
to `processing` on `Tool_approval_settled`), and `active` when it finishes,
errors, or is interrupted. Keepers can also rename an active Slack agent session
(`agents.sessions.rename`) or explicitly close it (`Session_closed`). On a newly
opened root DM thread, the initial `agents.sessions.setStatus` (`processing`)
call also includes an optional `title` derived from the opening prompt (at most
80 UTF-8 codepoints) so the session is created and titled atomically without
overwriting later user edits.

Observational `agent_view` events (`app_home_opened`, `app_context_changed`,
`agent_session_title_changed`) are recorded in gateway metrics and acknowledged
without starting turns:
- **`app_context_changed` viewing-context cache**: a bounded, thread-safe
  in-memory cache (`lib/gate/slack_context_cache.ml`) keyed by
  `(app, team_id, user_id)` (with `(app, team_id)` fallback when Slack omits
  `user_id`) is updated on `app_context_changed` and `app_home_opened` (and
  cleared when `context_entities` is empty). Viewing-context entities carried on
  `message.im` — or recalled from this cache when `message.im` omits inline
  `context_entities` — are persisted into the operation's `surface_context`
  (`[Co-view context]`) so the Keeper sees what the user is viewing in Slack.
- **Dynamic suggested prompts**: when `app_home_opened` arrives for the Messages
  tab (`tab = "messages"`) on a resolved Keeper, the gateway best-effort calls
  `assistant.threads.setSuggestedPrompts` (omitting `thread_ts` per Slack
  `agent_view` rules) with up to 4 Keeper-tailored prompts without blocking ACK.

The session exists only for an app with `features.agent_view` in its manifest.
Slack shows a stop button while the session is `processing`; pressing it sends
`agent_session_stopped` (`lib/server/server_slack_session_stop.ml`). The
gateway finds the Keeper the way it finds a message's (the channel row, else
the workspace's direct-messages row), interrupts that Keeper's running work for
the thread and cancels its queued work for the thread, queued work first so the
Owner does not claim it in between. An interrupted turn still sets the session
`active` on its way out. Only work whose Slack message was posted before the
stop's `event_ts` stops, so a stop Slack delivers late does not reach a message
posted after it. The Keeper itself is not paused.

**Live text streaming & plan updates**: A Slack reply is one stream message
(`chat.startStream`, `chat.appendStream`, `chat.stopStream`; scope `chat:write`,
no new event). `Text_delta` tokens stream live as `Markdown_text` chunks while
strictly preserving RFC `a-connector-reply-is-the-turns-answer`: if a tool call
starts after pre-tool narration text was already streamed, the narration stream
is discarded/replaced cleanly so zero pre-tool narration survives in the final
channel reply. Streams with tool calls use `task_display_mode: "plan"` and emit
`Plan_update` chunks alongside task cards (`in_progress` → `complete` / `error`)
inside Slack's collapsible plan block. At `Run_finished`, matching streamed
prefixes append only the remaining suffix plus `feedback_buttons` in
`chat.stopStream`; replies past 12,000 markdown characters continue in follow-up
thread messages. Past 50 cards, or once Slack ends the stream 10 minutes after
it started, a new stream message carries the open cards on. A turn without a
visible answer deletes its stream. A channel stream names its recipient (the
user and workspace of the message the turn answers); a reply with no thread or
no recipient falls back to plain `chat.postMessage`
(`lib/gate/slack_chat_stream.ml`, `lib/keeper/keeper_chat_slack.ml`,
`lib/keeper/keeper_chat_slack_cards.ml`).

**Interactive tool approval buttons**: When a Slack turn pauses on
`Tool_approval_requested`, the session moves to `suspended`. Interactive Block
Kit Approve/Deny prompts (`lib/gate/slack_tool_approval.ml`) with **승인**
(`primary`) and **거절** (`danger`) buttons (showing the tool name, redacted
argument preview, and reason) are posted and accepted **only** for Operator
Keepers when `[slack] trigger_policy = "user_only:<USER_ID>"` names an explicit
Slack operator. Under `mention_only`, `mention_or_thread`, or `all` — or for
Person Keepers — clickable buttons are suppressed and approval falls back to
the Dashboard or TUI so external Slack users can never self-approve held tool
calls. Interactive clicks are verified against the owning Slack app/channel,
registered prompt coordinates (`message_ts`), Operator Keeper authority, and
the configured `user_only` operator ID. Authorized clicks claim single
`chat.update` ownership before settling `Keeper_tool_approval_registry` (so
the Slack actor mention is preserved without duplicate updates), return the
session to `processing`, and retain timed-out prompt coordinates for
`Keeper_late_approval.ttl_sec` so racing late clicks remain verifiable and can
be remembered once.

**Multimodal files (`files:read` & `files:write`)**:
- *Inbound files (`files:read`)*: the gateway answers Slack within its
  3-second window and keeps only each file's metadata on the chat operation
  (`slack_file`: Slack file ID, name, MIME type, size, private download URL).
  The turn downloads the files when it starts
  (`lib/server/server_slack_inbound_files.ml`) with the app's bot token, taken
  through the same lookup a reply uses: through the shared app, a channel no
  longer bound to the Keeper reads nothing. An event in a Slack Connect
  channel names a file by ID only (`file_access: check_file_info`); the turn
  asks `files.info` for the name, type, size and URL before it decides.
  Downloads go through a strict HTTPS Slack-host guard (`*.slack.com` /
  `files.slack.com`, never forwarding the `Authorization` header across
  non-Slack redirects) under one deadline per message. Images
  the model takes (`image/png`, `image/jpeg`, `image/gif`, `image/webp`) are
  bounded by `vision.max_image_bytes` and handed on as images; documents and
  UTF-8 text in a type the attachment store names (`lib/media_format`,
  `Text_format.of_mime`) are bounded by the store and handed on as documents,
  the way a dashboard upload arrives. A message's images share
  `vision.max_image_bytes` and its documents share one store upload. A file
  Slack types as an archive, an executable, audio or video is not
  downloaded; one Slack types as `application/octet-stream` is judged by its
  bytes. A file the turn does not read adds one line to the
  message with the reason, such as a missing download URL or Slack answering
  `200 text/html` (a sign-in page) instead of the file, and one warning to the
  server log with the file's ID and declared type. The message text
  always keeps one line per file.
- *Outbound file uploads (`files:write`)*: Keeper-generated local media and
  `keeper_surface_post` file attachments upload via Slack's 3-step external
  upload flow (`files.getUploadURLExternal` → binary `POST` to Slack upload URL
  → `files.completeUploadExternal`), falling back gracefully to URL blocks when
  no local file exists or upload fails.

The answer carries feedback buttons (`context_actions` with
`feedback_buttons`) under its last piece. Each button's `value` names the
Keeper, the turn and the rating (`lib/gate/slack_feedback.ml`). A click
increments `masc_slack_feedback_total{keeper, rating}` and writes one log line
with the Keeper, the turn and the rating; nothing is stored, and the click
starts no turn. A click counts only when its channel belongs to the Keeper the
button names (the channel row, else the workspace's direct-messages row): a
bot can post buttons with any value. Every click counts, so one person
pressing twice counts twice. A status, a notice and a turn without an answer
carry no buttons, and neither does a message sent because Slack refused a
stream call.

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

Connection state comes from `GET /api/v1/gate/connectors`. Keeper bindings use
`POST /api/v1/gate/connector/bind?name=<id>` and
`POST /api/v1/gate/connector/unbind?name=<id>`. Per-Keeper dedicated Slack apps
use `POST /api/v1/gate/connector/slack/apps` and
`DELETE /api/v1/gate/connector/slack/apps` (Admin session required) with live
hot-reload and zero server restart. Configuration panels provide
credential/permission instructions. Gateways start with the server (and
per-Keeper Slack apps can be added, rotated, or removed live); connection
configuration and actual remote connectivity are separate observations.
