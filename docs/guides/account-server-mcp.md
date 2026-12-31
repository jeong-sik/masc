# The MCP endpoint of a person on the account server

A multi-account installation runs the account server. A person who was
invited to it can connect an MCP client with a personal access token (PAT)
and work with their own Keepers from that client. This guide covers what
the endpoint serves, how to connect, and what it does not do yet.

How an operator sets the account server up is in
[Setting up the account server](account-server-setup.md). Every way into the
server is in [Signing in](sign-in.md).

## What the endpoint serves

`POST /mcp` on the address of the account server is the MCP endpoint of the
server. One JSON-RPC message per request. A client of a revision that uses
sessions sends `initialize` first: the answer carries an `Mcp-Session-Id`
header, and each later request sends that header back. A client of revision
2026-07-28 sends no session.

| Method | Answer |
| --- | --- |
| `initialize` | The negotiated revision and the server, and the new session in the `Mcp-Session-Id` response header. |
| `server/discover` | The supported revisions, for a client of revision 2026-07-28. |
| `ping` | An empty result. |
| `tools/list` | The tools of the server. For a person, an Admin or a Member, the tools below are on the list too. |
| `tools/call` | The result of the tool. |
| a notification | 202 with no body. |

The server has more methods than these (`resources/*`, `prompts/*`,
`subscriptions/listen`). This guide does not cover them.

A request of a session-based revision without the header is a 400,
`Mcp-Session-Id header required`, unless it is `initialize`, `ping`,
`server/discover` or the `initialized` notification. Those four also pass
with an id the server does not have. Any other method with such an id is a
404, `Unknown Mcp-Session-Id`: send `initialize` again. An id that is not 1
to 128 characters of `A-Za-z0-9._:-` is a 400, `Invalid MCP session ID`.

| Tool | What it does | Effect the PAT needs |
| --- | --- | --- |
| `masc_whoami` | Who the server takes the credential for, which provider a person signs in with, the role, and the permission set that narrows it. | `read_state` |
| `masc_my_runtimes` | Your subscriptions and the Runtimes on them. | `manage_own_provider` |
| `masc_my_keepers` | Your Keepers, each with its Runtime and who reads it. | `manage_own_keeper` |
| `masc_my_keeper_create` | Makes a Keeper you own, with your instructions and its mode when you give them. | `manage_own_keeper` |
| `masc_my_keeper_assign` | Gives one of your Keepers one of your Runtimes. | `manage_own_keeper` |
| `masc_my_keeper_readers` | Puts one of your Keepers in the shared pool, where everyone who can read the workspace state reads it in full, tool results and memory included, or takes it out. The pool only reads. | `manage_own_keeper` |
| `masc_my_keeper_turn` | Sends a Keeper a message and returns its answer. The Keeper goes on in its conversation. | `manage_own_keeper`, `invoke_model`, `use_tool` |
| `masc_my_keeper_conversation_new` | Starts a new conversation of a Keeper. | `manage_own_keeper` |
| `masc_my_keeper_conversation` | Reads what you asked a Keeper and what it answered. | `manage_own_keeper`, `read_state` |
| `masc_my_keeper_conversation_delete` | Deletes a conversation of yours, and asks Claude Code to purge what it keeps of it. | `manage_own_keeper` |
| `masc_my_patches` | Lists the patches you can read, their owners, edit permissions, undeliverable cables, revisions and TOML. Personal tokens omit patches with panel seats. | `read_state` |
| `masc_my_patch_jacks` | The modules a cable may connect and the ports they have, or the jacks of one module. | `read_state` |
| `masc_my_patch_save` | Saves a patch. A new one is yours. The answer names its cables that wake no Keeper. | `use_tool` |
| `masc_my_patch_delete` | Deletes your patch or a shared one. | `use_tool` |

Each Runtime and Keeper tool calls the function behind the matching control
of the person's page (`/`), after the same check. The patch tools call what
the Patchbay screen's save and delete call, after the check GraphQL makes;
see [Patches](#patches). The text of a tool result is the JSON
that page reads. A refusal comes back as a tool result with `isError: true`
and the sentence of the refusal. The tools of a Keeper's turn and
conversation give `{"error": <sentence>, "code": <code>}`; the codes are
listed under [Error codes of a turn and a conversation](#error-codes-of-a-turn-and-a-conversation).

A Keeper or a Runtime of another person is answered as one that is not
there. A Keeper name is your own: another person can have a Keeper of the
same name, and each of you lists, assigns and runs only your own.

`masc_my_keeper_create` also writes the definition the server starts the
Keeper from:

- Enter `instructions` in **개별 지시문** on the personal Keeper form.
  The counter above the field shows UTF-8 bytes. If you exceed 12,288 bytes
  (12 KiB), shorten the text by the amount shown. The first conversation
  and later turns use the saved instructions. You cannot edit them after
  creation. Without them the Keeper is told to answer your messages.
- `activation_mode` is `on_demand` (the default: the Keeper runs when your
  message or a patch wakes it) or `autonomous` (it also takes turns of its own,
  on your subscription). A post on the board, a schedule and a message from
  somebody else wake it in neither mode. Such messages are shown to it, the
  newest ones only, in a turn that a patch opens or that it takes on its own.
  In the dashboard, open **Personal** and create a Keeper. **실행 방식**
  starts at **부를 때만**. Select **스스로 시작** only if you want periodic
  turns on your account after a model is connected. The form sends your
  choice even when you keep the default. It assigns the selected model
  only if this request saved both the name and the settings. The model must
  still be offered when the request completes.

The answer names `definition`: `written`, or `existing` when the Keeper had
one. To give a Keeper from before a definition, make it again with the same
name. A call that gives other instructions or another mode than the Keeper has
is a 409. The Keeper keeps its settings. Choose a new name for different settings.

If saving the settings failed, the name may already appear in **Personal**.
Open the creation form and enter the same name, instructions and mode.
Choose **설정 확인 또는 복구**. The server writes missing settings and leaves
existing ones unchanged. Check the model in the Keeper's settings afterward.
The form never changes a model when completing or reopening an existing Keeper.

If another window connected a model first, the creation form keeps that
choice. The dashboard sends `if_unassigned: true` with the initial request
to `/api/v1/auth/keepers/assign`. Repeating the same choice returns
`existing`. A different choice gets `409 runtime_already_assigned`.
To change models, open the Keeper's settings or use `masc_my_keeper_assign`.

**Personal chat requires Claude Code.** This covers `masc_my_keeper_turn`
and the dashboard's **개인 Keeper** page. The account server refuses Codex
with `403 native_tools_refused` before it starts a thread because its native
tools could read other people's accounts.

The server reads the definition on each Claude Code turn and passes its
instructions separately from your message, including when you resume a
conversation. The conversation records your message as you wrote it.

If the server cannot read the definition for a Claude Code turn, it returns `503 server_unavailable`
before opening a conversation or saving your message. If creation stopped
after recording the name, repeat `masc_my_keeper_create` with the same name,
instructions and activation mode to write the missing definition. Ask the
operator to check an unreadable file.

The server looks for new definitions every 30 seconds by default
(`[supervisor]` in `runtime.toml`) and runs the Keeper in the Docker sandbox
with the `base` image, which setup builds. A server without them refuses the
start. You are not told: its log says so, and `/health?full=1` lists the Keeper
under `configured_without_meta_names`. An `autonomous` Keeper takes no turn
of its own before it has a Runtime. After `masc_my_keeper_assign` it begins by
itself, as a rule within five minutes.

The list does not decide what a call may do: each call is judged by the
credential on its own. A read-only PAT lists the `masc_my_*` tools and is
refused at the call, for example `masc_my_keepers` with `the scope of the PAT
does not allow manage_own_keeper`. The server's own tools are on the list too.
A token with `read_state` calls the tools that need only `read_state`, such as
`masc_board_list`, `masc_wiki_read` and `masc_status`. No token calls a tool
that needs the Admin's permission, such as `masc_keeper_up`, whatever its scope
and whoever made it: the refusal says that a PAT does not get `CanAdmin`. An
Admin does that work in the dashboard.

## Connect a client

1. Sign in at `/` on the account server. The browser goes on to the
   dashboard at `/dashboard#/account`.
2. Connect a subscription in **Account → My Model Accounts**
   (`/dashboard#/account/providers`). The endpoint has no tool for this
   step: the login of a CLI needs the browser.
3. In **Account → Access Tokens** (`/dashboard#/account/pats`), give the
   token a name that says where it goes, pick the **MCP Full** scope preset
   and press **Issue Token**. The token carries this scope, which every tool
   needs:

   ```json
   {"runtimes":"all","channels":["direct"],"allowed_effects":["invoke_model","manage_own_keeper","manage_own_provider","read_state","use_tool"]}
   ```

   The other preset, **Read-Only**, holds `read_state` alone.
   It calls `masc_whoami`, `masc_my_patches`, `masc_my_patch_jacks` and the
   server's tools that need only `read_state`, and the other tools above
   refuse it. A script that issues a token itself
   (`POST /api/v1/auth/pats`) sends
   `{"name": "...", "scope": {...}, "expires_at_ms": ...}` with the members in
   this order, and the labels of `allowed_effects` in ascending order; another
   order is refused. `expires_at_ms` is `null` for a token that does not
   expire.

   A turn runs on your subscription, so the token must allow it as a turn:
   its scope holds `invoke_model` and `use_tool`, the `direct` channel, and
   the Runtime of the Keeper (`"runtimes":"all"`, or a list that names it).
   A token without them still lists, makes and assigns Keepers, and its
   turn is refused with a 403.
4. Copy the token. The page shows it once.
5. Give the client the URL and the token as a bearer header. With Claude
   Code:

   ```sh
   claude mcp add --transport http masc-account https://<host>/mcp \
     --header "Authorization: Bearer <token>"
   ```

Revoking the token in Account → Access Tokens takes effect on the next request: each
request is judged by its token before the session is read, so a revoked token
reaches no session. `DELETE /mcp` with the `Mcp-Session-Id` header ends a
session (204). `GET /mcp` with the header opens the event stream of the
session. A stream that was open at the revocation, that one or the answer of
a `subscriptions/listen`, delivers nothing more: it judges the token again
before each event, and ends at the next one, or at its next keepalive (30
seconds) when it is quiet.

## Check it by hand

Two requests: `initialize` opens a session, and `tools/call` uses it. The
commands need `curl` and `awk`, and your token in `MASC_PAT`.

```sh
sid=$(curl -sS -D - -o /dev/null https://<host>/mcp \
  -H "Authorization: Bearer $MASC_PAT" \
  -H 'Content-Type: application/json' \
  -H 'Accept: application/json, text/event-stream' \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"check","version":"1"}}}' \
  | awk 'tolower($1)=="mcp-session-id:" {print $2}' | tr -d '\r')

curl -sS https://<host>/mcp \
  -H "Authorization: Bearer $MASC_PAT" \
  -H 'Content-Type: application/json' \
  -H 'Accept: application/json, text/event-stream' \
  -H "Mcp-Session-Id: $sid" \
  -d '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"masc_whoami","arguments":{}}}'
```

When `$sid` is empty, the first request was refused or the server is still
starting (see below): run it again without `-o /dev/null` and read the status
line. The second answer is a
`text/event-stream` with one event. Its `data:` line is a JSON-RPC result
whose text holds your principal, `"identity_provider"` (`google`, `github` or
`local_operator`; a service credential, whose `principal.kind` is `service`,
has none), your role, `"permission_set"` (the permission set that narrows
your role, or `null`) and `"binding":{"kind":"pat",...}`.

| Status | Meaning |
| --- | --- |
| 200 | A JSON-RPC answer. A tool that refused is still a 200, with `isError`. |
| 202 | A notification was taken. |
| 204 | `DELETE /mcp` ended the session. |
| 400 | The body is not one JSON-RPC message, the `Accept` header does not take both `application/json` and `text/event-stream`, the MCP routing headers disagree with the body, a method that needs a session came without `Mcp-Session-Id` (`POST`, `DELETE`), or the `Mcp-Session-Id` it came with is not a valid id (`POST`, `DELETE`). |
| 401 | No credential, or one the server does not take: a revoked or expired PAT, an old bearer such as `admin.token`. |
| 403 | A browser session without the same origin or the CSRF token. |
| 404 | A method that needs a session came with an `Mcp-Session-Id` the server does not have. Send `initialize` again. |
| 413 | The message is over the size limit: 20 MiB by default, 64 KiB while the server is still starting. |
| 503 | The server cannot read its accounts, or `GET` or `DELETE /mcp` came while the server is still starting. Try again later. |

While the server is still starting, `POST /mcp` runs the tools in the table
above only, and answers a message over 64 KiB with a 413. A `tools/list` sent
then waits until the server is up and gets the whole list. A client that stops
waiting sooner keeps the tools it had. It lists them again when it hears
`notifications/tools/list_changed` on a `subscriptions/listen` stream; a client
without that stream has to connect again.

## Conversations

A Keeper on a Claude Code Runtime has one conversation at a time. Its first
turn starts one, and each later turn goes on in it: the Keeper has read
what you asked before and what it answered. The answer of
`masc_my_keeper_turn` names the conversation in `conversation_id`, and
`continued` is `true` when the turn resumed it.

- **What the server keeps.** The message and the answer of each turn are
  written to the disk of the server, in a directory of your own beside the
  logins of your subscriptions. Whoever runs the server can read that
  directory.
- **One subscription per conversation.** A conversation stays on the
  subscription it began on. When you give the Keeper a Runtime of another
  subscription, its next turn is refused. Start a new conversation with
  `masc_my_keeper_conversation_new`, or give the Keeper a Runtime of the
  first subscription again.
- **Turns that keep failing.** When Claude Code no longer has the session
  of a conversation, each turn of it ends without an answer, and the
  answer says to start a new conversation when that keeps happening. The
  server cannot tell that from another failure and starts no session by
  itself: start a new conversation.
- **A new conversation is yours to start.** `masc_my_keeper_conversation_new`
  starts one. The Keeper's next turn has read none of the earlier turns.
  The earlier conversations stay recorded, and no turn goes on in them.
  While a turn runs on the subscription of the current conversation, the
  start is refused: start it when the turn has ended.
- **Reading it back.** `masc_my_keeper_conversation` answers the turns of
  the current conversation, and the list of the Keeper's conversations.
  Name one of them in `conversation_id` to read an earlier one. Each
  listed conversation names the subscription it began on
  (`provider_account_id`), so you can tell before a turn that the current
  one is bound to another subscription than the Keeper's Runtime. A turn is
  `answered`, `failed`, or `unrecorded` when the server stopped before the
  turn ended. A failed or unrecorded turn with `model_may_have_read: true`
  may still be part of what the Keeper remembers: the client was started
  with your message. The whole conversation comes in one answer. When the
  server stopped in the middle of writing a row, the read is refused with
  503 `conversation_row_half_written` until a new conversation of the
  Keeper, or its next turn on a Claude Code Runtime, cuts that row.
  Reading again does not cut it.
- **A failed turn is not sent again.** The server does not start the turn
  over, and it starts no new conversation in place of one whose turn
  failed. Send the message again when you want it answered.
- **Deleting a conversation.** `masc_my_keeper_conversation_delete`
  removes a conversation of yours from the disk of the server: its turns
  and the directory its turns ran in. When a turn of it started Claude
  Code, the server also asks Claude Code to purge what it keeps of that
  directory on the login of the subscription (`claude purge`, which Claude
  Code has from 2.1.288). `vendor_copy` in the answer says what became of
  that copy: `removed`, `none` when no turn of the conversation started
  Claude Code, or `may_remain` when Claude Code is older, did not purge
  it, or did not start. From then on no read shows the conversation and
  no turn goes on in it. A Keeper whose current conversation you deleted
  has none until its next turn starts one. An earlier conversation does
  not come back.
- **What a deletion keeps.** The server keeps that the conversation was
  there and was deleted: its id, its Keeper, its subscription and when it
  started, with no message and no answer. When a restore of the server's
  files brings the conversation back, the server deletes it again at its
  next start.
- **A deletion that did not finish.** When the server cannot remove all
  of the files, the deletion is refused with 503
  `conversation_not_deleted`. The list shows the conversation with
  `"deletion": "failed"`, and no read or turn reaches it. Ask again to
  delete it. A deletion the server stopped in ends when the server starts
  again, or when you ask again.

## Patches

A patch of the Patchbay wires events to Keepers. You save one as a TOML
document, the same document the Patchbay screen edits.

- **A new patch is yours.** `masc_my_patch_save` records you as its owner.
  Its cables reach your own Keepers and the Keepers no person owns, not
  another person's. While your account is turned off, no cable of your
  patches wakes a Keeper. A service account owns no patch: its new patch is
  shared. `masc_my_keepers` gives the `engine_name` of each of your Keepers,
  and `keeper:<engine_name>.in.inbox` is its inbox.
- **A saved cable can wake nobody.** A save does not refuse such a cable.
  `undelivered_cables` names it with its `cable_id`, `to` and `reason`, in
  the answer of the save and in each patch `masc_my_patches` lists, whether
  the patch is enabled or not. A cable into a group or another module is not
  judged.

  | `reason` | Meaning |
  | --- | --- |
  | `keeper_absent` | The server has no definition of that Keeper. A Keeper you made before the server wrote definitions has none: it answers your turns, and no cable wakes it. Make it again with the same name, and it gets one. |
  | `owner_mismatch` | The Keeper is another person's. |
  | `operator_patch_required` | The Keeper takes events only from its owner's patches and the operator's. |
  | `patch_owner_inactive` | The account of the patch's owner is turned off. |

- **Saving over a patch keeps whose it is.** You save over your own patches
  and the shared ones. Only its owner saves over a person's patch, and only
  the operator saves over the operator's. A document that names another
  owner is refused.
- **Checking access in the dashboard.** The workflow list and the Patchbay
  editor show the owner of a personal patch. A patch you cannot edit opens
  in view mode. Applying a preset with that ID saves a disabled copy under
  a new ID. The dashboard reads `authority.editable` and
  `authority.deletable` separately from GraphQL. An operator can delete
  another person's patch after confirmation, even though they cannot
  edit it.
- **Which patches you can read.** Only an operator session sees patches
  with panel seats because their TOML carries model instructions. This
  includes disabled drafts. A personal access token omits these patches
  even when the operator issued it. Other patches remain visible.
  Each entry in `masc_my_patches` gives its `authority` (`operator`, `shared`
  or `owned`). An owned patch also gives `owner` and `mine`.
  The `editable` field says whether you can save the patch unchanged.
  Without `use_tool`, both `mine` and `editable` are false.
  `refused_patches` lists what the server does not read: a file that does
  not parse, a patch set aside for a cycle or a walk law, and the patches
  folder when it cannot be read. Each comes by id or file name and reason,
  without the detail, which can name host paths.
- **Two sessions can change one patch.** Each patch comes with its
  `revision`, the SHA-256 of its `toml`. Send the revision you read as
  `expected_revision`, and the save is refused when the patch was saved
  again or deleted since. Then read it again, make your change in that
  `toml`, and save it with that revision. Without `expected_revision`, a save
  replaces what is stored.
- **The jacks you can wire.** `masc_my_patch_jacks` lists what a cable may
  name outside a patch, as your token may read it. `modules` holds groups of
  modules that have the same ports, such as every Keeper. `addresses` names
  the modules of a group, and its ports are given once, so the answer stays
  small. A jack is an address, a dot and a port: `keeper:alpha` and
  `in.inbox` make `keeper:alpha.in.inbox`.

  | In a group | For a cable's | Each has |
  | --- | --- | --- |
  | `out_ports` | `from` | `port`, `operator_only`, `own_keeper_only`, and `produced`: whether something sends on it. |
  | `in_ports` | `to` | `port`, `operator_only` and `own_keeper_only`. |
  | `in_port_forms` | `to` | `form`, `operator_only` and `own_keeper_only`. The port takes a number: in `in.quorum:<k>`, write how many members of the group get the event in place of `<k>`, at least 1. |

  Only an operator's patch may name a port with `operator_only: true`, so a
  save of yours that does is refused. Your patch may name a port with
  `own_keeper_only: true` only at a Keeper of yours. Wire
  `out.connector_message` to `in.connector_turn` and
  `out.connector_answer` to `in.connector_reply` at that same Keeper.
  Set `review = ""` on the answer. A writer filter such as
  `when = "writer:guest,stranger"` selects the authors that use the cable.
  A `gate` can hold their turns. The connector still decides admission.
  Only an operator can install a review walk, a judge or a tool approval rule,
  or wire `out.owner_mention`, the channel posts in which someone calls the
  owner of the Keeper's Slack app, or `out.tool_input`, the tool calls that a
  judge decides on before they run. The judge gets the calls that reach the
  approval Gate. A tool of an attached service does, also one that only reads.
  These do not: `keeper_identity_resource`, `keeper_identity_rest`, Board
  posts, tasks, messages and work for other Keepers, schedules, the wiki, the
  browser, published artifacts, add-on tools and what a Keeper saves in its own
  folder or memory.
- **One module at a time.** Give `module`, such as `group:<id>` or
  `tool:<name>`, and `out_jacks`, `in_jacks` and `in_jack_forms` hold the
  jacks of that module alone, each written in full. Ask this way for the
  modules that are in no group: `addons` holds the address of each add-on,
  which has ports of its own, and `tools` the name of each tool, which has
  four out jacks. An address the grammar refuses, or a module the server
  does not offer you, is an error with the reason.
- **Goals that ended.** `finished_goals` holds the Goals that are completed
  or dropped. They have the ports of `domain:goals`. One of them sends
  nothing more unless it is reopened.
- **What the list does not promise.** A save still checks the cable as a
  whole: `route_owner` needs a task the event points at, and a schedule's
  output goes only to a Keeper's inbox. An add-on's jacks are listed while
  the add-on is turned off too. Utilities, panels and walks are declared inside a
  patch, so no jack of theirs is listed.
- **What your token reads.** A token never reads as the operator, so it
  reads only the add-ons it may see. A schedule is
  listed while it has not ended, when you may read it and its delivery is
  `patchbay`. An Admin's Patchbay screen reads as the operator and shows
  more jacks than the Admin's token lists.
- **What the server could not read.** Without `module`, `unread_stores` names
  each store the server could not read: `goals`, `schedules` or
  `sub_boards`. The modules in it are missing from the answer.
  `refused_groups` and `refused_addons` list the group and add-on files the
  server does not read, each with `group` or `addon` and `reason`, without
  the detail. A group folder that cannot be read is `groups`; an add-on file
  that names no add-on is shown by its file name. A `group:<id>` listed there
  offers no jack until its file reads.
- **Deleting.** `masc_my_patch_delete` deletes your own patch or a shared
  one. The operator may delete any patch.
- **Refusals.** A save the patch grammar or the walk laws refuse answers its
  reason, and names `masc_my_patch_jacks` when a cable's jack is why.
  `create_only: true` refuses a save when the id is already stored,
  so a new patch does not replace one by accident. It does not go with
  `expected_revision`, which names a patch that is stored. A token is a
  person without `CanAdmin`, so it never saves an operator patch, even an
  Admin's.

## Error codes of a turn and a conversation

`masc_my_keeper_turn`, `masc_my_keeper_conversation_new`,
`masc_my_keeper_conversation` and `masc_my_keeper_conversation_delete`,
and the routes behind them, refuse with
`{"error": <sentence>, "code": <code>}`. Tell the cases apart by `code`;
the sentence may change. The code of a failed turn is the `failure` the
read of the conversation shows for that turn.

| Status | `code` | Meaning |
| --- | --- | --- |
| 400 | `invalid_request` | The arguments are not of the shape the tool reads, or the name cannot be one of a Keeper. |
| 400 | `message_too_long` | The message is longer than 4096 bytes. |
| 400 | `message_blank` | The message is blank. |
| 400 | `runtime_not_supported` | The Runtime of the Keeper is neither a Claude Code nor a Codex Runtime. |
| 400 | `account_runtime_invalid` | The runtime of the subscription does not load from the configuration of the server. |
| 403 | `turn_refused` | The authorization refused the turn, for example for a PAT whose scope does not cover it. |
| 403 | `native_tools_refused` | The client would start with tools that reach the homes of other people. |
| 403 | `deletion_refused` | Your account is not active, so it deletes no conversation. |
| 404 | `unknown_keeper` | No Keeper of yours has this name. |
| 404 | `unknown_conversation` | The Keeper has no conversation of this id, or, for a deletion, you have none. A deleted conversation is one of these. |
| 404 | `unknown_account` | The subscription of the Keeper's Runtime has no login of yours. |
| 409 | `keeper_has_no_runtime` | The Keeper has no Runtime. Give it one first. |
| 409 | `account_call_running` | A turn or a check of the subscription runs. Try again when it ends. |
| 409 | `conversation_on_other_subscription` | The current conversation began on another subscription. Start a new conversation. |
| 409 | `runtime_reassigned` | The Keeper got another Runtime during the request. |
| 409 | `not_signed_in` | The subscription of the Runtime is not signed in. |
| 409 | `key_missing` | The account of the Runtime runs on an API key, and the key is not on the server. No client started. Replace the key of the account. |
| 409 | `key_unreadable` | The account of the Runtime runs on an API key, and the server cannot read its key file. No client started. Replace the key of the account. When the answer stays the same, the operator looks at the key folder of the account. |
| 409 | `key_refused` | The account of the Runtime runs on an API key, and the vendor answered 401 to it. The client started, and the conversation holds the turn as one that failed. Replace the key of the account with one the vendor takes. |
| 429 | `no_quota` | The subscription has no quota left. |
| 500 | `configuration_refused` | The client refused the configuration of the Runtime. |
| 500 | `conversation_row_not_understood` | The record of the conversation has a row the server does not understand. |
| 500 | `internal_error` | A state the server does not expect. Its log has the detail. |
| 502 | `no_answer` | The client ended the turn without an answer. When the turns of a conversation keep failing, start a new conversation. |
| 503 | `not_started` | The client did not start. |
| 503 | `answer_unrecorded` | The Keeper answered, and the server could not record the answer. |
| 503 | `conversation_row_half_written` | A stopped server left the last row of the record half written. A new conversation, or the Keeper's next turn on a Claude Code Runtime, cuts it. |
| 503 | `conversation_record_unavailable` | The server could not read or write the record of the conversation. |
| 503 | `conversation_not_deleted` | The server could not remove all the files of the conversation. The list shows it with `"deletion": "failed"`. Ask again to delete it. |
| 503 | `server_unavailable` | If the message says the definition is missing, repeat `masc_my_keeper_create` with the original settings. Ask the operator to check a damaged definition. For a temporary outage, try again later. |
| 504 | `silent` | The client sent nothing for 120 seconds. |

A refusal before the tool reaches the route, such as a PAT without the
Keeper effect, has no `code`.

## Limits

- **One answer per request.** `masc_my_keeper_turn` holds the request open
  until the Runtime answers. The server gives a turn up when the client of
  the Runtime is silent for 120 seconds. An MCP client with a shorter
  request timeout ends the call first; raise that timeout if turns are cut
  off.
- **One call of a subscription at a time.** A second turn on the same
  subscription while one runs is refused, and so are a new conversation of
  a Keeper whose current conversation is on that subscription and the
  deletion of a conversation that began on it.
- **No OAuth.** A 401 carries `WWW-Authenticate: Bearer`, which names no
  authorization server, and the server publishes no protected resource
  metadata, so a client that connects only through MCP OAuth cannot connect.
  Use a client that sends a bearer header.
