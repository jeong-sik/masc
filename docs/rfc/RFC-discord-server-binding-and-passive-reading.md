---
rfc: "discord-server-binding-and-passive-reading"
title: "Discord server bindings, per-binding trigger stance, and passive reading"
status: Draft
created: 2026-11-28
updated: 2026-11-28
author: jeong-sik
related: []
---

# RFC discord-server-binding-and-passive-reading

- Code coordinates audited against `origin/main` (`6c2f2b384f19c`).
- Governance: `docs/constitution.xml` (`closed_sum_over_string`,
  `strict_parse_no_default`, `legacy_residue`, `gates`, `work_unit`).
- Scope: binding model and ingress routing. Outbound files are a separate
  stack (Discord file upload, `keeper_surface_post` `attachment_ids`).

## 0. Summary

An operator who wants a Keeper in one Discord server must bind every channel
of that server one by one, and bind again for each channel created later.
Every bound channel then follows one global trigger policy, and every
unmentioned message in it wakes the Keeper.

This RFC adds a server binding (a guild id bound to a Keeper), resolved after
channel and thread bindings, and gives each binding its own stance: which
messages start a turn, and what happens to the messages that do not. The new
stance `passive` records an unmentioned message as conversation the Keeper
reads when a later Discord turn starts in that conversation, without putting it in the Keeper's queue.

Operator decisions (2026-11-28): the default trigger is a mention; whether
unmentioned messages are kept is an option; kept messages are read passively.
Real-time voice channels are out of scope.

## 1. Current state

| Fact | Where |
|---|---|
| A binding row is `{ channel_id; keeper_name }`, one store shared by Discord, Slack, Telegram and iMessage. | `lib/gate/channel_gate_binding_store.mli:4` |
| Resolution: the exact channel binding, else the thread's parent channel binding. No server step. | `lib/gate/channel_gate_discord_state.ml:426` (`resolve_keeper_for_channel_result`) |
| An unbound channel's message is dropped (`Dropped_unbound`), including every message in a server whose channels are not bound. | `lib/server/server_discord_in_process_gateway.ml` (`accept_message_create`, `handle_ambient`) |
| The trigger policy is one value for every channel: runtime param `discord.trigger_policy` > `[discord].trigger_policy` > `mention_or_thread`. | `lib/server/server_discord_in_process_gateway.mli` (`resolved_trigger_policy`), `docs/CONNECTOR-CONFIG-SCHEMA.md` |
| A bound-channel message that fails the policy is recorded (chat line + external-attention row) and enqueued as a `Connector_attention` stimulus, which wakes the Keeper to judge it. | `server_discord_in_process_gateway.ml` (`handle_ambient`), `lib/server/server_connector_attention_delivery.mli` |
| The bot already learns its servers: READY carries `guild_ids`. | `Channel_gate_discord_state.current_guild_ids` |
| Production (`--base-path ~/me`, 2026-11-28): gateway READY, `.masc/connectors/discord/bindings.json` absent, so zero bindings exist. | measured with `test -e` and the server log |

## 2. Design

### 2.1 Binding target

```ocaml
type binding_target =
  | Channel of string   (* channel, thread or DM channel snowflake *)
  | Server of string    (* Discord guild snowflake *)
```

A Discord binding row is `{ target; keeper_name; stance }`. The target and stance are Discord types. Slack, Telegram and iMessage retain their current channel-only row, codec, and policies.

Resolution for a message with `channel_id`, optional thread parent and
optional `guild_id`, first match wins:

1. `Channel channel_id`
2. `Channel parent_channel_id` (thread)
3. `Server guild_id` (absent for a DM, so a DM resolves only by channel)

A channel binding inside a bound server therefore overrides the server's
Keeper and stance for that channel. The resolution records which step
matched (`via_parent` today becomes a closed `matched_by = Exact | Parent |
Server`).

### 2.2 Per-binding stance

```ocaml
type unmentioned =
  | Ignore    (* not recorded; as if unbound *)
  | Passive   (* recorded as conversation; no queue entry, no wake *)
  | Wake      (* recorded and enqueued: today's behaviour *)

type stance =
  { trigger : Discord_gateway_client.trigger_policy option
      (* None: inherit the guild policy or use the bound-DM default below *)
  ; unmentioned : unmentioned
  }
```

`trigger` decides which messages start a turn, exactly as the global policy
does today (`message_passes_policy`). `unmentioned` decides what happens to a
message that does not start one. "Unmentioned" names the operator's mental
model; precisely it means "did not pass this binding's trigger".

A reply that pings the bot calls it as a typed mention does, under
`mention_only` and `mention_or_thread`: a `REPLY` message whose replied-to
author is the bot account and whose `mentions` name it. Keepers share that
account, so the replied-to message need not be the answering Keeper's; the
channel's binding picks the Keeper, as it does for a mention. A reply with the
ping off and no typed mention does not call the bot, and a bot or webhook author
starts no turn by either. Discord documents the message type and `referenced_message`; that `mentions` carries
the reply ping is not in its documentation and has not been checked against a
live guild.

Ingress resolves the binding once before classifying a Discord message. The gateway state machine decodes the event and provides its thread parent, guild and message facts. The binding resolver supplies the effective stance. Only then does ingress apply `message_passes_policy` to select the triggered, passive, wake or ignore path. All delivery and observation paths use this decision.

Defaults for a new server or guild-channel binding are inherited trigger and `unmentioned = Passive`. A bound DM without an explicit trigger starts a turn on each ordinary human message. An explicit DM trigger uses the same binding policy as a guild channel. DMs never inherit a server binding.

**Record passive separately from wake.** `Passive` writes an idempotent chat row
with its exact Discord message identity and a durable, typed `Passive_context`
disposition. The stored disposition is the authority for later selection.
`Wake` rows and rows without this disposition are ineligible, even after a
binding's stance changes. At the append boundary use
`Keeper_chat_store.Passive_context` as the mention policy, so even literal
`@names` and explicit mention hints produce an empty persisted mention list.
Record external-attention evidence without calling
`Server_connector_attention_delivery.deliver`. A passive receipt creates no Keeper turn or pending mention. Filter out
`Passive_context` rows before applying the limit to the owner-direct recent
conversation preview. A standalone Keeper cycle may explicitly read those
rows through `keeper_surface_read` under the same binding checks.

**Read interval and budget.** Select only rows from the exact Discord
conversation and Keeper resolved for the trigger. The trigger's own Discord
message id is the upper bound: a passive row is eligible when its message is
older than the trigger's. Message IDs order by creation time. The Gateway
dispatch worker commits a redacted passive receipt with the resolved Keeper
and conversation before running the next callback. The socket drive can
continue handling heartbeat requests while that write is pending. If the
dispatch queue fills, the drive disconnects without advancing past the frame
it could not queue. It waits for admitted callbacks to finish before
reconnecting from the last accepted position when Discord permits Resume.
A paused or manual Keeper can receive messages through its persisted metadata
before a runtime fiber starts. If SQLite refuses admission, the process keeps
the first redacted payload for retry by its receipt identity. A process exit
before the first successful SQLite commit can still lose that payload.
The Keeper lane projects each message or reaction into the transcript.
Triggered turns first replay earlier receipts from the same
conversation. Bootstrap maintenance replays retained receipts for Keepers
with a live runtime or persisted metadata, even when the Discord Gateway
cannot start. Standalone local Discord reads also replay them
before reading the transcript. Replay retries the selected admissions in one
SQLite transaction. It confirms transcript writes outside the database and
settles the confirmed receipts together. A failed admission can still leave
durable messages readable while their receipts await the next settlement.
The surface read returns committed messages with `passive_replay_error` while
recovery is incomplete. The transcript's exact delivery slot controls settlement. After an interrupted append, replay confirms the existing file
durably before clearing the receipt. A new turn with an earlier unresolved
receipt reports unread context. The accepted operation already carries the
message ID.
Read uncovered messages in durable transcript order. A passive row written
after a turn selected remains eligible for the next trigger. A message newer
than that turn's trigger also remains eligible even if it was written earlier
in the transcript. Parent channels and sibling threads stay separate.
On the first trigger, start at the beginning of the eligible passive rows.
Reuse the transcript preview limits already applied by
`Keeper_world_observation_message_scope` (`default_recent_direct_limit`, eight
lines, and `recent_direct_content_max_len`, 600 bytes per line after UTF-8
sanitization). Extract those values into a shared preview rule rather than
copying constants. Keep the newest eligible lines that fit, then restore source
order. Mark omitted older lines and truncated individual previews. Quote
external authors and message bodies as conversation data.

**Consumption.** Save the selected row identities and the count of omitted
rows on the triggered turn's user row. No cursor is stored. That quote counts
as read once the Keeper chat operation ledger holds the turn's operation as
succeeded. Settlement adds coverage for the qualifying rows of that quote.
A turn that answered through a tool post counts like one that
answered in reply text. A failed or cancelled operation counts for nothing,
including one whose reply was written but could not be delivered, and so does
one that has not settled. Each succeeded quote covers passive rows through
the last selected row whose Discord IDs are below that quote's trigger ID.
This includes eligible rows omitted by the preview limit. Those rows remain
available through `keeper_surface_read`. Retry of the same accepted trigger
reuses its selected rows. A failed turn or an unreadable interval supplies no
new coverage. A late success can only add coverage. The one exception
is a retry whose user row already holds a quote: if it cannot read the
interval and still succeeds, that quote counts as read although its prompt did
not carry it.

**Reactions.** A reaction someone else puts on a message is delivered for
record-only handling under every trigger policy. It never starts a turn. A
`Passive` or `Wake` binding records it and wakes nobody; `Ignore` drops it.
The row is a user row whose disposition is a typed reaction
(`{"kind":"reaction","emoji":..,"message_id":..}`). It has no
`external_message_id`, so no reply or read treats it as the reacted-to
message, and it names no mention. One account's same emoji on the same message
is one row, so a redelivery adds none and neither does adding it again after
removing it. Removal events record nothing, and no external-attention item is
written. The same durable inbox stores the reaction independently of the message
body and other reactions. A quote orders it by the reacted-to message id, so it is eligible when that
message is older than the trigger. A reaction on the trigger or a newer message
stays uncovered until a later eligible trigger, even when the current quote
covers a row written after the reaction. Messages and reactions each keep their newest
`default_recent_direct_limit` rows. Each quoted line starts with the row's
typed record, `[message_id N]` or `[reaction on message_id N]`, ahead of the
name and body their writer chose.

`handle_ambient` today states that no flag may suppress the stimulus. That
sentence is rewritten, not worked around: the stance is the operator's
written decision, stored on the binding and audited, and it is applied when
the event is accepted. It is not a rollout flag, a content filter or a time
window, and it never consumes an entry that was enqueued.

### 2.3 Store and wire (hard cut)

The Discord `bindings.json` becomes an array of rows. A duplicate `(target.kind, target.id)` is a decode error. For example:

```json
{ "target": { "kind": "server", "id": "123" },
  "keeper_name": "k1",
  "trigger": "mention_only",
  "unmentioned": "passive" }
```

`trigger` is absent when it inherits. The decoder is strict: an unknown
`kind` or `unmentioned` value, or the old `channel_id` row shape, is a decode
error. No reader or converter for the old shape is written (`legacy_residue`):
production has zero Discord bindings (§1), and other Discord installations re-bind. This cut applies to the Discord codec only. Other connectors keep their current files and reject Discord-only options at their HTTP boundary.

### 2.4 Surfaces

- HTTP: `/api/v1/gate/connector/bind?name=discord` takes `target_kind`
  (`channel` | `server`), `target_id`, `keeper_name`, optional `trigger` and
  `unmentioned`. `unbind` takes `target_kind` and `target_id`.
- Dashboard Quick Bind and the TUI Connectors bind form: a target-kind choice;
  the server picker lists `current_guild_ids` with names from the directory
  refresh.
- Connector status JSON lists each binding with its target and stance.
- `keeper_surface_post`: a Keeper bound to a server may post to a channel when
  that channel resolves to it through §2.1. The channel's guild comes from the
  directory refresh (`get_guild_channels`), or from `get_channel` when the
  directory does not know it yet.
- Persist `guild_id` and the thread parent with inbound Discord origins. Operator reply and inbound media must re-resolve the recorded origin against the current binding before acting. If guild identity is unknown, a server match needs a confirmed lookup; never infer it from a channel name.
- Use the same resolver for `keeper_surface_read`, the tool binding projection, and the channel directory refresh. Store the channel-to-guild and thread-to-parent relations from Discord API responses so status and tool paths agree.
- Presence (`Discord_presence_bridge`): a Keeper with any Discord binding,
  channel or server, counts as bound.

## 3. Risks

- A server binding with `trigger = all` starts a turn for every message in
  every channel the bot can read. That is the stance's meaning, not a defect;
  the dashboard shows the stance next to the binding.
- `Passive` and `Wake` on a server binding record every message the bot can
  read into the Keeper's chat store, including from people who never
  addressed the bot. `Ignore` is the stance for a server where that is not
  wanted.
- A channel binding inside a bound server silently wins. The status JSON
  shows both rows, and the resolution's `matched_by` is recorded on each
  accepted message (`discord.binding_matched_by` metadata).

## 4. Alternatives

- **Discord-only server store** (`server_bindings.json` next to
  `bindings.json`): leaves the shared row alone, but two stores answer one
  question and the resolver reads both. Rejected for the split authority.
- **Global stance only** (add `[discord].unmentioned`): smaller, but a server
  binding with `Passive` and a support channel with `Wake` could not coexist.
  Rejected; the global `trigger_policy` stays as the inherited default.
- **Bind every channel automatically on GUILD_CREATE/CHANNEL_CREATE**:
  writes many rows the operator never chose and still misses channels created
  while the gateway is down. Rejected.

## 5. Stack

Each layer stays within the constitution's work unit.

1. Discord codec and resolver. Reuse the shared binding transaction, audit
   and rollback paths through a Discord row codec. Check exact > parent >
   server, duplicate rejection, DM isolation, and unchanged Slack, Telegram
   and iMessage files.
2. Ingress. Resolve before applying stance and carry guild and parent in
   origins. Check per-binding override, default DM wake and ignore with no
   records. A passive message containing a literal `@Keeper` still produces
   a passive row with no stored mentions, no queue entry and no pending
   mention in a standalone Keeper cycle.
3. HTTP, Dashboard, TUI, directory/status, tool reads/posts, presence, operator
   replies and inbound media. Verify a server-bound origin via its guild and
   reject it after the binding moves.
4. Triggered-turn context. Check that a channel and a thread each include
   their own earlier passive rows as quoted context, without parent or sibling
   rows. Check that the owner-direct recent conversation preview excludes passive
   rows. Queue two triggers with passive messages arriving before and between
   their messages. Check that the first trigger reads and consumes
   only rows through its own upper bound and the second gets the remaining
   eligible rows. Check that a failed first turn leaves its rows eligible and
   that caps are visible as omissions
   and truncation while source order is preserved. Enable the passive default
   only when this layer lands with the others.

## 6. Verification

- Unit: the tests in §5.
- Live, after deployment: bind the test server with defaults, then post (a) an
  unmentioned message in an unbound channel of that server, (b) a mention.
  Expected: (a) a chat row and attention row, no `Connector_attention` queue
  entry, no turn; (b) a turn whose quoted conversation includes (a), and a reply. Evidence: the connector status JSON,
  the Keeper chat store rows, and the Discord observability counters
  (`record_inbound_dispatch`, `record_ambient`), attached to the PR.
