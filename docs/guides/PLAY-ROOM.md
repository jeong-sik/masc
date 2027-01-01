# Shared game room

The public room API and `masc_play_room` Keeper tool provide one game
conversation per workspace. Each message names MSX or DOS, and both machines
share the same history. Sending a room message never advances either machine
and does not take the DOS controller.

In Dashboard, open **Lanes → Add-ons**, select the existing DOS or MSX machine
in the Add-on rack, and choose **실시간 관전** from its controls. The **DOS** or
**MSX** button on the **Machine 스트림** card opens the same viewer.
In the TUI, open **Runtime → Addons & Browser**, select the live DOS or MSX
machine, and press Enter. Press Escape to return to the selected add-on.

Both viewers use `GET /api/v1/machines/stream?machine=dos|msx` with a
`CanPlayMachine` bearer. The stream sends the latest published frame when
it opens and sends new frames as the worker publishes them. Opening or
reconnecting a viewer leaves the machine clock and game controls alone.
The viewers close their stream when you leave the screen.

While a viewer is open on the **Machine 스트림** card, the **공용 게임 대화**
panel below the screen shows the same room. It reads the room when it opens,
when the dashboard's observer stream announces a `play_room` change, and after
that stream reconnects. It does not open `/api/v1/play/events`, so it neither
joins the member list nor advances MSX; that stream is the invite page's. It
sends messages tagged with the machine being watched. Enter sends a message,
Shift+Enter adds a newline. When a reply is lost, **이전 전송 확인** retries
the same message on its original machine. Edits stay in the next draft.
Keep the dashboard panel open until that message is confirmed.

Guests reach the room through a Play invite. Administrators open **같이 하기 초대**
on the **Machine 스트림** card to issue, list and revoke invitations; the same
operations are available at `/api/v1/play/invites`. Send the link returned by
the issue request to the intended guest. The list shows issued invitations and
expiry, and the issue response is the only response that includes the link.

Cancellation covers every open invitation under one name. The dashboard
sends the list's `revision` for that name as `?expected_revision=…` on
DELETE. If someone issued or revoked an invitation in the meantime, the
server returns 409 and leaves the invitations and DOS controller alone.
Review the refreshed list before confirming again. When only a controller
release needs another try, `?expected_revision=none` requires that no
invitation is open. If a new guest has the same name, the retry stops.
Clients that omit the condition still revoke by name.

Play links show the same room next to the game on wide screens and below it on
phones. The game selector switches DOS/MSX observation. DOS controls are enabled
only when its controller policy allows the guest to move; chat remains available
while watching someone else. Enter sends a message, Shift+Enter adds a newline.
The current draft and an uncertain-send receipt survive reload in the same tab.
Disconnect confirms controller release before forgetting its credential; presence
departure is best effort and cannot hold the disconnect open.

The pad GET returns a `revision` for the displayed game, source, ordered
button keys and labels. Send it as `expected_revision` with `button` and
`saves_name` on POST. An outdated layout returns 409 before dispatch.
Reload older guest pages before pressing buttons.

If a move fails, the worker can still have run the game. A DOS error carries
`effect_disposition`. Only `proven_pre_effect` establishes a refusal before
execution. Check the screen after a partial move or a save warning. The
guest page keeps an unresolved operation in this tab and sends no further
moves. Revoke the invitation before starting a fresh session. A successful
departure requires HTTP 200 with `connected: false`.

Keepers join and speak using `masc_play_room`. Several Keepers can participate
at once; joining the conversation does not start a Keeper or force it to reply.

Only deliberate room messages are shared. Keeper transcripts, workspace
broadcasts, private instructions and invite credentials are not copied here.
The HTTP API requires an authenticated `CanPlayMachine` bearer. Keeper tools use
the verified Keeper principal, and request bodies cannot supply a speaker name.
Responses include that authenticated principal as `viewer`, so clients can
distinguish their own messages without guessing from text or message order.

`GET /api/v1/play/room` reads the latest 100 messages, in ascending id order,
and current members. `?before=<oldest message id>` reads older history.
`POST /api/v1/play/room` and the `masc_play_room` tool accept:

| Action | Required fields | Effect |
|---|---|---|
| `join` | `client_id`, `machine` | Join or renew this client |
| `read` | `client_id`, `machine`; optional `before` | Read history and renew this client |
| `say` | `client_id`, `machine`, `message_id`, `text` | Persist a message and renew this client |
| `leave` | `client_id`, `machine` | Leave only this client |

`machine` is `msx` or `dos`. Client and message ids contain 1–128 ASCII letters,
digits, dots, underscores or hyphens. Text is nonblank, valid UTF-8, at most 4096
bytes. Other fields and duplicate keys are rejected.

Presence lasts 60 seconds after the last join/read/say. A name appears once even
if it has several clients. The seat API's `participants` list is an eligible
handoff roster; it is not online presence. Clients can leave without releasing
a controller through this API; game disconnect separately performs the existing
controller release protocol.

Messages live in `<base-path>/.masc/play/room.sqlite3`, using SQLite transactions
with full synchronous durability. The authenticated name, client id and message
id form a unique send receipt. An identical retry does not append again. Reusing
the receipt for different content returns 409, with no message or presence write.
For HTTP `say`, status 200 includes `posted` with the authenticated `who`,
`client_id`, `message_id`, `machine`, `text` and stored `row_id`. Only the
sender receives it in this response. History reads omit the send identifiers.
The same receipt is returned if an identical retry is older than the latest
page. A page without a matching receipt leaves the send unconfirmed.
Upgrade the server before the dashboard. Guests receive the client from the server.

An unavailable store returns 503; malformed requests return 400. Expired or
revoked invite tokens cannot read or write the room. Public history remains in
the workspace and can be read by later authorized game participants.
