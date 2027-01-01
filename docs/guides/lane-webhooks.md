# Connect a webhook to Patchbay

The Webhook Lane gives a patch two jacks. A signed incoming event rings
`out.received`. A cable into `in.act:send` sends the source event and its
typed references to an HTTPS receiver. The installation selects the two keys,
ports and receiver address.

## Find an existing installation

As an admin, open **Lanes → Add-ons**, choose the installation, then find
**Webhook 설정** in the detail pane. Check the filename and the saved connections.
Select **TOML 열기** to review or edit the `[[webhooks]]` entries.
If the file has no bindings yet, use **선언 파일 → 열기** to add the first one.

From **커넥터 타임라인 → 기록**, choose **Webhook 설정** on a receipt to go directly
to that installation's settings. For example, `#/lanes/addons/webhook?view=settings`
opens the current declaration for the installation named `webhook`, even when
its last worker is in history. Check the applied revision in Add-ons before
relying on a change. Opening the settings does not send a webhook.

## Install the Webhook Lane

MASC carries the webhook package. Its worker is `masc-addon-worker webhook`,
which the release installer puts beside `masc`, with
`masc-native-addon-launcher`.

As the workspace operator, save this declaration under
`<resolved-config-root>/lane-addons/webhook.toml`, or use the Lane declaration
editor. Replace the destination with your receiver.

```toml
id = "webhook"
run_id = "webhook-demo"
package = "webhook"
operator_authority = true

[[webhooks]]
id = "incoming"
direction = "inbound"
protocol = "masc_v1"
identity = { kind = "installation" }
output_id = "received"
secret_name = "signing"

[[webhooks]]
id = "outgoing"
direction = "outbound"
protocol = "masc_v1"
identity = { kind = "installation" }
action_id = "send"
destination = "https://receiver.example/events"
secret_name = "signing"

[binding]
sources = []
```

Then write the package folder. This writes the packages the declarations
name and the packages `masc-addon-worker` runs, `webhook` among them;
the release installer runs it too, unless it is run with `--no-seed`:

```sh
masc carried-addon-setup --declared
```

In Lane Add-ons, check that the installation `webhook` is attached to run
`webhook-demo` at the applied revision. A running installation and its declared
bindings identify the jacks in Patchbay.

## Credentials and identities

For installation identity, copy the exact keys agreed with the sender and
receiver into their separate private directories. The host reads each key
from its owner-only, single-link file.

```sh
WEBHOOK_KEYS="$WEBHOOK_BASE/.masc/secrets/lane-webhooks/webhook"
install -d -m 700 "$WEBHOOK_KEYS/incoming" "$WEBHOOK_KEYS/outgoing"
install -m 600 /secure/path/incoming-key "$WEBHOOK_KEYS/incoming/signing"
install -m 600 /secure/path/outgoing-key "$WEBHOOK_KEYS/outgoing/signing"
```

For `masc_v1`, every file byte, including any final newline, is part of the
HMAC key. Keep keys on the host and share each one only with its peer.

### Give a Keeper its own connection

Use the same Keeper identity on every binding of that installation. The
bundled package supports personal connections with `sources = []`.

```toml
identity = { kind = "keeper", keeper = "builder" }
```

The operator first saves the declaration and obtains its source revision from
the Lane declaration editor. The owner of `builder` then provisions each
binding using an authenticated session with private mutation access to that
Keeper. Browser sessions include their normal CSRF header.

```http
POST /api/v1/keepers/builder/webhook-credentials
Content-Type: application/json

{"installation_id":"webhook","binding_id":"incoming","expected_source_revision":"<source-revision>","key":"<agreed-signing-key>"}
```

Repeat for `outgoing` with its own key. For a personal `masc_v1` connection,
agree on the exact UTF-8 text of the key. For `standard_v1`, use the
`whsec_` serialization described below. HTTP 200 with `state="provisioned"`
acknowledges the private write. Confirm that Lane Add-ons has applied
the installation before sending an event.

For recovery that should only fill an empty credential, add
`"create_only": true` to the same request. This applies to both the Keeper
route and `POST /api/v1/lane-addons/webhook-credentials`. Publication fails
with HTTP 409 if a key already exists (`code="credential_exists"`) or the
declaration revision changed (`code="declaration_changed"`). HTTP 503 can
also occur after publication, when the host cannot sync the directory or
verify the stored key. Read the connection again after either status before
continuing. A missing key in an earlier
inventory does not reserve the slot. Omit `create_only` for an explicit
rotation. Other values, including `false` and `null`, are rejected.

Each approval binds the connection and key to the authenticated owner and
immutable Keeper ID. A replacement Keeper with the same name supplies a new
grant. If the operator changes the endpoint, port, protocol or worker
configuration, the owner supplies the new declaration revision and approves
the changed connection.

## Two cables

In the Patchbay rack, select the Webhook Add-on’s `received` output, then
the recipient Keeper’s inbox. For outbound delivery, select the Task
submission output, then the installation’s `send` action and save the patch.
Connecting an action requires operator authority.

The same connections can be saved under `<resolved-config-root>/patches/`
as TOML. Replace `receiver` with the Keeper that should wake.

```toml
[patch]
name = "Webhook input and task delivery"
enabled = true
operator_authority = true

[[cables]]
id = "incoming-to-keeper"
from = "addon:webhook-demo/webhook.out.received"
to = "keeper:receiver.in.inbox"
wake = "now"
when = "any"
exclude_actor = false

[[cables]]
id = "submitted-to-webhook"
from = "domain:tasks.out.task_submitted"
to = "addon:webhook-demo/webhook.in.act:send"
when = "any"
exclude_actor = false
```

The same action can receive a Goal event. For example, wire
`goal:release.out.criterion_reviewed` to
`addon:webhook-demo/webhook.in.act:send` to send a review of Goal `release`.
The outgoing request includes the original event ID, revision, typed references
and the originating patch and cable.

Wire `panel:review.out.settled` or `panel:review.out.degraded` to the
installed send action to deliver the final result. The receiver reads
`payload.panel_result` from the signed request. A settled result contains
`outcome` and either `resolved_answer` for one response or `responses` for a
collection. A comparison also includes its structured `decision`. Each item
in a collection contains the contributing utility's `id` and `answer`, with
a `decision` only for a comparison. Items retain incoming cable order.
A collection also includes `missing_count`, the number of its direct response
inputs that produced no answer. This excludes the original question and
includes calls blocked before invocation. Zero means every connected response
was available. The receiver does not get the failed input IDs or diagnostics.

For example, three calls feed a collection that requires two answers. If two
succeed, its output can be

```json
{
  "outcome": "settled",
  "responses": [
    {"id": "proposal", "answer": "Try one region first."},
    {"id": "evidence", "answer": "We only have data for that region."}
  ],
  "missing_count": 1
}
```

A degraded result contains `outcome` and a `reason` object with its public
`kind`. For example, a settled recommendation can look like this.

```json
{
  "outcome": "settled",
  "decision": {"kind": "recommend", "action": "publish", "rationale": "Review complete"},
  "resolved_answer": "Ready to publish."
}
```

`refs` identifies the panel run and evidence revision checked by the host.
A Gate or Switch can forward that same terminal occurrence. Only the connected output is sent. Other answers, the original prompt and
private diagnostics stay in the evidence store.

## Receive and read an event

Send a POST with `Content-Type: application/json` to
`/api/v1/lane-webhooks/webhook/incoming`. For `masc_v1`, give the sender's
stable occurrence ID and its payload in the JSON body.

```json
{"delivery_id":"sender-event-42","payload":{"status":"ready"}}
```

Set `X-MASC-Signature` to `sha256=` followed by the lowercase hex HMAC-SHA256
of the exact transmitted bytes. A new event returns HTTP 202 with
`{"event_id":"webhook:<sha256>","state":"retained"}`. A retry with the same
signed ID, original body, identity and output returns `already_retained`.
Reusing the ID for different content returns 409. A successful retry keeps the
original receipt across key rotation. HTTP 202 confirms durable receipt.
Patchbay routes the event after the response. A Keeper it is delivered to
gets one row in its queue, however many times the sender retries.

For a PR review request, the [review wake guide](keeper-review-wake.md)
shows how to check this receipt against the cable, the turn that received
the event and the reviews GitHub links to the requested commit.

That row names the event ID. To read the evidence the Keeper passes it as `webhook_event_id` to
`masc_lane_evidence`. Authenticated HTTP readers can use
`GET /api/v1/lane-webhook-receipts/<event_id>` for the origin, body digest and
decoded payload. Append `/body` for the original request bytes. Slack
form receipts withhold their raw bytes, as described below. Access follows
the installation or personal owner and the concrete wired recipients.

Once a day, masc removes the receipts that last arrived more than a day ago. A
receipt that still waits to be routed, or to be read by a Keeper it was delivered
to, stays until that is done. A tool call that waits for an approval does not
keep the receipt it names. If the receipt is gone when the call is approved, masc
refuses a call to a tool that
[acts on a delivery as its recipient](#act-on-a-delivery-as-its-recipient). To
keep receipts longer, set `webhook_retention_days` under `[maintenance]` in
`runtime.toml`. The list of deliveries in the Dashboard keeps its rows for
`jsonl_retention_days`, 30 by default. They still show the event and how often it
came, without the payload.

### Choose what a Keeper receives

Set **Keeper에 전달할 정보** in the inbound connection or add `turn_context`
to its `[[webhooks]]` table. `deliver_when` decides which events reach the
cable. The cable chooses the Keeper and when to wake it. `turn_context`
chooses the facts that accompany each event in the receiving turn.

```toml
deliver_when = { "/action" = ["paid", "refunded"] }
turn_context = ["/order/id", "/action", "/retry"]
```

The list names distinct JSON Pointers in the decoded payload. A
`webhook_context` row carries the host `event_id`, the receipt time `received_at` in Unix
seconds and `context.fields` keyed by these pointers. Booleans and integers
that fit an OCaml `int` keep their types. Larger integers are withheld.
In the editor, quote a path with a trailing space as a JSON string,
for example `"/order "`. A string value must match a
literal allowed by `deliver_when` at that path. Missing values have
`{"status":"missing"}`. Other values have `{"status":"withheld"}`. No network
request is made for this option. Use the same JSON Pointer syntax as for
delivery conditions.

For one public GitHub.com project, an installation-owned `github_v1` input
can instead use the [PR review example](keeper-review-wake.md).
Both PR modes require one repository at `/repository/full_name` and allowed
strings at `/action`. The server checks the `pull_request`
[event type](https://docs.github.com/en/webhooks/using-webhooks/best-practices-for-using-webhooks#check-the-event-type-and-action-before-processing-the-event),
the signed base and head repositories, public visibility, PR identifiers and
commit. Even an identical body on `pull_request_review` yields
`invalid_source`. Use the list option for private projects, other hosts and forks.

- `turn_context = "github_public_pull_request_receipt"` passes the repository,
  PR number, identifiers, action and `received` facts from the signed event.
  `current.status` is `not_requested`. The server makes no request and uses no
  cached observation. The reviewer can compare each `received.head` with a
  separate current read, including when several pushes arrive in one turn.
- `turn_context = "github_public_pull_request"` also
  [reads the PR](https://docs.github.com/en/rest/pulls/pulls#get-a-pull-request)
  with an anonymous GET to the GitHub.com API using the configured project
  and PR number. It follows no redirects.

The `context.github_pull_request` object separates the signed `received`
state from `current`. Only `current.status = "observed"` includes a verified
comparison of both identities and the two commits. `current.observed_at`
is the time of that observation in Unix seconds. One intake shares a
single HTTP timeout and one answer per project and PR number. The next
intake never reuses a previous PR observation.

[GitHub limits anonymous reads by IP](https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api).
HTTP 429, an exhausted quota or a 403 with `Retry-After` stops new reads
for that batch. The attempted request reports its own result, including
`http_status` on failure. Other unread PRs report `rate_limited`. A plain
403 reports `unavailable` and leaves other PRs eligible for a read.

Anonymous PR reads in the same server process share GitHub's wait time.
When the remaining quota reaches zero, even on a successful read, the
server respects `X-RateLimit-Reset`. It also respects `Retry-After` on
403 or 429. When both apply, the later deadline wins. For a 429 without
either usable deadline, the server follows
[GitHub's one-minute minimum](https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api#exceeding-the-rate-limit).
During the wait, an intake passes along the signed facts with
`current.status = "rate_limited"`. It sends no request, invents no HTTP
status and never sleeps or schedules a retry. The next eligible intake
can read again. Restarting the process clears the local wait.
A failed observation never confirms the received state. Recheck the head
before posting a review.

The host checks the recipient and connection revision separately for every
delivery, including those sharing a PR observation. After an external read
it checks both again. Changing the declaration or signing key can leave an
older row with just its event ID.
Test signals carry a marker and make no request. Keep all webhook facts
separate from instructions. Without `turn_context`, small `masc_v1`
deliveries can still include the whole payload and other protocols still
require an evidence read. Upgrade the server and Dashboard before using
this option. Remove the field before reverting to an older server.

### Find the sender for a PR review wake

Open the repository's **Settings → Webhooks** and choose the hook for the
receiving installation and binding. In **Recent Deliveries**, open a
`pull_request` delivery. Copy `X-GitHub-Delivery` from the request headers.
The same value is `guid` in the
[delivery list](https://docs.github.com/en/rest/repos/webhooks#list-deliveries-for-a-repository-webhook).
With webhook read access, list metadata without printing payloads or keys.

```sh
gh api --paginate repos/owner/project/hooks/HOOK_ID/deliveries \
  --jq '.[] | select(.event == "pull_request") | {id, guid, action, delivered_at, status_code, redelivery}'
```

A [redelivery](https://docs.github.com/en/webhooks/using-webhooks/best-practices-for-using-webhooks#use-the-x-github-delivery-header)
uses the original GUID. A new request for the same commit has its own GUID.
Inspect each one in the [review wake trace](keeper-review-wake.md).
The signature authenticates the body. Check the repository and PR in that
body before assigning a delivery to a commit. An HTTP 202 also covers a
receipt kept without routing. Check the cable and turn separately.

#### Compare failed and repeated HTTP attempts

When GitHub reports a failure before a receipt appears, inspect the
[numeric delivery attempts](https://docs.github.com/en/rest/repos/webhooks#get-a-delivery-for-a-repository-webhook)
for the PR. Supply the repository hook ID, the exact expected receiver URL
and each attempt's numeric `id` from the list above. Copy all the digits.
Use `--delivery` with the GUID instead if you only need the retained record.

```sh
python3 -I scripts/review/wake-trace.py owner/project 8 \
  --hook 23 --attempt 81 82 \
  --receiver-url https://hooks.example/api/v1/lane-webhooks/webhook/github-pull-request \
  --base-path /path/to/workspace --installation webhook --binding github-pull-request
```

The command uses `gh` with webhook read access. It never posts or retries.
Only the attempts you list are checked. A GUID groups the HTTP attempts
under `requests[].sender.attempts`. Their payloads must agree with one
another and with any retained JSON. GitHub's copy cannot verify the
original signed bytes. The report omits the URL, headers and request and
response bodies.

`attempt_lookup.by_id` shows whether GitHub returned a record for each
attempt. A recorded HTTP 503 still counts as `read`. If a lookup fails,
its ID is `unavailable` and has no associated GUID, receipt, turn or review.
The command continues with the remaining attempts and prints the partial
report with `attempt_lookup.complete` set to `false`. It exits with status 3.
If every lookup fails, the command skips local records entirely.
An identity or payload mismatch rejects the report and exits with status 1.
Exit 0 means the requested reads completed, even if some receipts are missing.

| GitHub attempts | Local receipt | What to check |
|---|---|---|
| 503, then 202 on the same GUID | One receipt | Check the cable and turn. A failure before ingress never increments the local retry counter. |
| 202 | Missing | Check the installation, binding and retention. A missing record alone cannot establish a loss. |
| Failed | Missing | Check server readiness, the current PR head, draft status and outstanding reviews. |

Before a [manual redelivery](https://docs.github.com/en/rest/repos/webhooks#redeliver-a-delivery-for-a-repository-webhook),
confirm the request is still needed and check for later attempts and
existing work. An HTTP failure alone cannot establish that nothing ran.
After a redelivery, include both attempt IDs and check the resulting turn.

### Deliver only some events

A sender often reports more than a Keeper should wake for. GitHub sends one
`pull_request_review` event for an approval, a comment and a change request
alike. Declare what the payload must hold in `deliver_when` on the inbound
connection:

```toml
[[webhooks]]
id = "github-changes-requested"
direction = "inbound"
protocol = "github_v1"
identity = { kind = "installation" }
output_id = "changes_requested"
secret_name = "github_changes_requested_key"
deliver_when = { "/action" = "submitted", "/review/state" = "changes_requested" }
```

- Each key is a [JSON Pointer](https://www.rfc-editor.org/rfc/rfc6901) into the
  payload that `masc_lane_evidence` shows. Every pointer must match. A missing
  field or a different type fails the match.
- A string requires an exact string match. An array of distinct strings
  accepts a single string equal to any entry. Empty arrays, duplicate entries
  and mixed types are rejected. A boolean compares only with JSON booleans.
- A delivery that does not meet the condition still gets HTTP 202 and keeps its
  receipt. It rings no cable. The server log names its event ID, and the cable
  has no passage record for it.
- A sender's retry keeps the decision made on first arrival.
- The Dashboard checks a test signal the same way. A matching test signal
  can reach a connected Keeper. Its reply says when the signal was not offered.
- Without `deliver_when`, every delivery is offered.

For example, a connection can accept two actions only when the work is
ready. A string `"false"` or a missing `draft` field will keep the receipt
without offering it to a cable.

```toml
deliver_when = { "/action" = ["opened", "reopened"], "/pull_request/draft" = false }
```

To offer only paid orders of at least 50,000 won, use this condition on an
inbound connection whose sender reports the amount in whole won.

```toml
deliver_when = { "/status" = "paid", "/amount" = { gte = 50000 } }
```

To set this up in the Dashboard, start an inbound webhook in Patchbay and
open **고급 설정**. For a saved connection, choose **편집** on the Webhook card.
Under **전달 조건**, choose **조건 추가** twice and fill in both rows.

| 본문 경로 | 비교 방법 | Value |
| --- | --- | --- |
| `/status` | 문자열 일치 | `paid` |
| `/amount` | 정수 이상 (≥) | `50000` |

Save the connection. An order with `{"status":"paid","amount":49999}`
keeps its receipt without entering the cable. An amount of `50000` on a paid
order reaches the cable. Delete the last condition and save to offer every
event again. Deleting a row and leaving its value blank have different effects.
An empty string matches only an empty string.

For a path that ends with a space or contains a line break, enter a JSON
string such as `"/order "` or `"/order\n/tenant"` in both the condition and
the event key. Each quoted path stays on one line. To match a value containing
carriage returns, choose **문자열 일치 (JSON 표기)** and enter a quoted string
such as `"paid\r\n"`. **문자열 일치** takes all text literally, including quotes.

Use one comparison per field. The choices are `gt` (greater than), `gte`
(at least), `lt` (less than), and `lte` (at most). Thresholds must be integers
from −9,007,199,254,740,991 through 9,007,199,254,740,991 so the Dashboard can
save them without rounding. The payload field must be a JSON integer.
For example, `50000` passes the amount check. The string `"50000"`, `50000.0`
and `5e4` do not. For fractional currencies, use an integer count of the
smallest unit the sender reports. If you set `event_key`, include both
`/status` and `/amount` along with the fields that identify the order.

### Tell repeats apart when the sender gives no ID

Some senders repeat a delivery and give no ID with it. masc does not compare
whole bodies, because a monitor that sends the same alarm twice reports two
events. For such a sender, name the payload fields that tell its events apart
in `event_key` on the inbound connection:

```toml
[[webhooks]]
id = "payments"
direction = "inbound"
protocol = "hmac_sha256_v1"
identity = { kind = "installation" }
output_id = "payment"
secret_name = "payments_key"
event_key = ["/orderId", "/status"]
```

Two deliveries with the same order and the same status are now one event. The
second one gets `already_retained` and the event ID of the first, adds a receipt
time, and rings no cable. The same order with another status is a new event.

- Name every field that changes when it is another event. With the order number
  alone, the payment and the refund of one order are one event, and the refund
  never reaches the Keeper. Read one receipt first: it shows the payload that
  these fields are read from.
- Each item is a [JSON Pointer](https://www.rfc-editor.org/rfc/rfc6901) into that
  payload. The value there must be an integer, or a string that is not blank. A
  delivery without such a value in every field is received as if there were no
  `event_key`. This includes an empty string that passes an exact condition.
  With no sender ID either, a retry is a new event.
- The rest of the body may differ, as when a retry carries a new time. The
  receipt keeps the first body, and the server log names its event ID.
- If the sender also gives an ID, the declared fields are used and not the ID.
- Only `hmac_sha256_v1` and `bearer_v1` take an `event_key`. The other protocols
  say where a sender names its delivery. If the connection has `deliver_when`,
  `event_key` must name every field that it reads. Otherwise a delivery that did
  not meet the condition could hide a later one that does. Kept receipts and
  offered deliveries have separate names. If you edit or remove the condition,
  a matching delivery can still be offered once.
- A key like `["/host", "/status"]` treats the second `down` in
  `down → up → down` as a repeat while the first receipt is kept. Include an
  occurrence ID or timestamp when the sender supplies one.
- A retained name can conflict (HTTP 409) after changing the connection's
  identity or output, or the installation's run ID.
- A repeat is known as long as its first receipt is kept: a day after the last
  arrival, or `webhook_retention_days` if you set it. Sent again after that, it
  is received anew and its Keepers are told again. A Keeper is not told if its
  row for the event left the queue earlier on the same UTC day, because a turn
  took it or someone cancelled or moved it. A Keeper that took the event as a
  radio panel is not told on any day. A walk, a panel run, an add-on action and
  a radio panel that it started before do not start again.
- Other fields make other names: after you change `event_key`, a repeat of an
  earlier delivery is a new event once. The owner of a personal connection has
  to approve its signing key again after such a change.
- The Dashboard shows these fields on the connection and lets you edit them.

### Act on a delivery as its recipient

A host-context tool may use an installation webhook as a work assignment.
Declare `"x-io.github.jeong-sik/masc.webhook-recipient": true` on the root
of its input schema and accept a string `webhook_event_id` in its properties.
The Keeper supplies the ID its queue row names. The host checks the
retained recipient grant against that Keeper's current identity and passes the
verified event ID on the **outer** `lane_call` envelope. A Keeper receiving
work through a group uses the same mechanism as a direct recipient. The grant
is written before the row is added, so a grant can exist for a row that was
refused. It proves neither an exclusive assignment nor a completed Keeper turn.
An operator who moves the row to another Keeper's queue moves the event ID,
not the grant, so that Keeper reads the body only if it was a recipient of
the event itself.

Require this outer field for assigned operations. Match it to the expected
event in the package's own outbox and recheck the work revision at commit.
The value inside `arguments` is only a request. A missing grant, a personal
connection, a changed principal or a caller outside the receiving Keepers
cannot establish an assignment. A worker on a host without this capability
must reject the assigned operation when the outer field is absent. Tools
without the annotation keep their existing calls.

### Declare a panel invitation

The Radio installer sets this field on a guest's private incoming
`masc_v1` connection with installation identity. It also sets it on
that guest's return line when the station uses `--steer`.

```toml
fork = { kind = "radio_panel", guest = "Guest.Name" }
```

This declaration belongs to the operator. The installation and its
signing key must still match the receipt. The signed body carries a
notice. The guest name and question stay out of it. A shared cue and
any connection without the declaration use the ordinary Keeper inbox.
The cable must actually have delivered the event to this guest. Only
the station can confirm an open question and accept its reply. A queued
read or reply checks the line again when its turn at the station arrives.
Rotating the key during that wait prevents dispatch.

The dashboard shows the guest and preserves it on edits to the
same line. Change the routing in the station configuration and publish
the station with its intended options. Automatic upgrades leave changed
webhooks for the operator to review.

Publishing a different package changes the authority recorded on new
deliveries, even when only the manifest path changes. Finish pending
questions before publishing. A fork that already claimed an old notice
cannot open it under the new authority or issue a new reply. The Keeper
receives the failure and the original `webhook_event_id` in its queue.
If a send was already attempted and its outcome is unknown, the original
recipient can still use the current inbox to verify closure of that exact
question. The send remains unconfirmed.

Before reverting to a server that predates this field, drain pending
forks and restore the previous webhook declarations or remove the
`fork` field from each affected connection. Older servers reject an
entire declaration containing an unknown field.

## Check a retry

Try this in a disposable local workspace with the `masc_v1` installation
above. Keep only the incoming binding. Use the [one-cable example](../examples/patches/03-webhook-receipt.toml)
as your only patch. Set its recipient to a stopped, registered Keeper and
enable the patch. A carry row waits in the Keeper's queue for its next turn, so
you can check the handoff without running a model. Verify the installation is
attached first.

Export `WEBHOOK_BASE` with the test workspace path and `MASC_PORT` with its
HTTP port. This example uses the default config root. Run it on the server
host with Python 3.

```python
import hmac, http.client, json, os, pathlib, uuid

root = pathlib.Path(os.environ["WEBHOOK_BASE"]) / ".masc"
key = (root / "secrets/lane-webhooks/webhook/incoming/signing").read_bytes()
delivery = str(uuid.uuid4())

def post(status):
    body = json.dumps({"delivery_id": delivery, "payload": {"status": status}}).encode()
    signature = "sha256=" + hmac.digest(key, body, "sha256").hex()
    client = http.client.HTTPConnection("127.0.0.1", int(os.environ["MASC_PORT"]))
    try:
        client.request("POST", "/api/v1/lane-webhooks/webhook/incoming", body,
                       {"Content-Type": "application/json", "X-MASC-Signature": signature})
        reply = client.getresponse()
        return reply.status, json.load(reply)
    finally:
        client.close()

results = [post("ready") for _ in range(10)]
assert all(code == 202 for code, _ in results)
assert [r["state"] for _, r in results] == ["retained"] + ["already_retained"] * 9
event, = {r["event_id"] for _, r in results}
assert post("different")[0] == 409
print("10 accepted requests, 1 event ID:", event)
```

This checks repeated delivery of identical bytes to one binding. Each new run
chooses a fresh delivery ID. Routing can finish after the HTTP response. Open
the cable in Lanes to check the handoff: its passage record shows one delivery
of that event to the Keeper, or why it was not delivered. A delivered row does
not tell you whether the Keeper later processed it.

## Standard Webhooks

Select `protocol = "standard_v1"` for peers sending UTF-8 JSON with symmetric
Standard Webhooks signatures. The signed `webhook-id` identifies the event even
when an intermediary adds its own HTTP idempotency header.
For ingress, set a positive `timestamp_tolerance_seconds` to match the sender's
clock agreement. Use `whsec_` followed by canonical Base64 of a 24–64 byte
key. The adapter accepts one trailing newline in a key file. It verifies
`webhook-id`, `webhook-timestamp` and the exact body against
`webhook-signature`. The [Svix branded headers](https://docs.svix.com/receiving/verifying-payloads/how-manual)
`svix-id`, `svix-timestamp` and `svix-signature` are also accepted as a complete
set. Send one set per request. Outbound deliveries use the standard names.
[Standard Webhooks specification](https://github.com/standard-webhooks/standard-webhooks/blob/main/spec/standard-webhooks.md)

## Slack commands and actions

Choose Slack and switch to inbound. Supply the app's Signing Secret and
a timestamp tolerance. Use the same public HTTPS address for the features
enabled in the Slack app.

| Slack setting | Request | Successful response |
| --- | --- | --- |
| Event Subscriptions | JSON URL verification | HTTP 200 with the challenge |
| Event Subscriptions | JSON event callback | HTTP 202 with a receipt |
| Public command URL check | Signed form with `ssl_check=1` | Empty HTTP 200 without an event |
| [Slash Commands](https://docs.slack.dev/interactivity/implementing-slash-commands/) | Form with `command` and optional `text` | Empty HTTP 200 after retention |
| [Interactivity & Shortcuts](https://docs.slack.dev/interactivity/handling-user-interaction/) | Form with a JSON `payload` for `block_actions`, `interactive_message`, `shortcut` or `message_action` | Empty HTTP 200 after retention |

Slack signs the exact form bytes with the request timestamp. Keep the
`application/x-www-form-urlencoded` content type when forwarding them. A
duplicate field or mixed command and interaction is rejected. The journal
keeps the authenticated bytes. The evidence endpoint and Keeper tools
expose selected command, actor, team, channel and action fields. They omit
one-use trigger IDs, callback URLs and service credentials. An explicit null
selection or empty selection list records a deselection. Access to
`/body` is disabled for Slack forms. Keep command text and action values
free of secrets.

Acknowledgement does not send a channel message or open a modal. Send a
reply through a separate connection if needed. The public route must be
fast enough for Slack's three-second acknowledgement window.

## CloudEvents and delivery history

In **연결 추가**, search for **CloudEvents**. Both choices receive one
[CloudEvents 1.0 HTTP event](https://github.com/cloudevents/spec/blob/v1.0.2/cloudevents/bindings/http-protocol-binding.md)
per request. Pick the authentication method your sender can supply. These
are MASC connection settings. CloudEvents describes the event format.

| Connection | Authentication | Event format |
| --- | --- | --- |
| `cloudevents_v1` | `Authorization: Bearer <token>` | Structured JSON or binary HTTP |
| `cloudevents_hmac_v1` | `X-Signature-256: sha256=<hex>` over the exact POST body using HMAC-SHA256 | Structured JSON only, so the signature covers the event attributes |

Copy the generated secret to the sender before closing the setup dialog.
Use HTTPS. Neither connection accepts batches, outbound cables or a timestamp
tolerance. Event time describes when something happened and may be absent.

For a Bearer connection, set `WEBHOOK_URL` to its inbound URL and
`WEBHOOK_TOKEN` to the shared token. A structured request carries the
context and data in one JSON object.

```sh
curl -sS "$WEBHOOK_URL" \
  -H "Authorization: Bearer $WEBHOOK_TOKEN" \
  -H 'Content-Type: application/cloudevents+json' \
  --data-binary '{"specversion":"1.0","source":"/studio/orders","type":"studio.order.ready","id":"order-42-ready","time":"2026-12-15T09:00:00+09:00","data":{"count":2}}'
```

A binary HTTP request moves the context into headers. This example sends
a separate event and declares its data as Markdown.

```sh
curl -sS "$WEBHOOK_URL" \
  -H "Authorization: Bearer $WEBHOOK_TOKEN" \
  -H 'ce-specversion: 1.0' -H 'ce-id: order-42-notes' \
  -H 'ce-source: /studio/orders' -H 'ce-type: studio.order.notes' \
  -H 'Content-Type: text/markdown' \
  --data-binary '**Packed** for dispatch'
```

The authorized receipt contains the full event as JSON in both modes.
Opaque data uses `data_base64`. The binary HTTP body is available as a
download from `/body`. Source and schema references are data. MASC does
not fetch a schema or grant access based on these values.

A [source and ID pair](https://github.com/cloudevents/spec/blob/v1.0.2/cloudevents/spec.md#context-attributes)
identifies an occurrence within the installation and binding. Retry the
same bytes with the same context and connection. A changed payload or
transfer mode under the same identity returns 409. A new occurrence needs a
fresh ID. Accepted retries keep the original event and add a receipt time.
The **수신 이력** section under **내용 보기** shows the latest 100 accepted
deliveries for that event, newest attempt first. Earlier requests already
deduplicated before history recording began cannot be reconstructed.

**커넥터 타임라인 → 기록** initially groups records by first receipt. Choose
**발생 시각** to sort and filter the loaded events by their reported time,
falling back to first receipt where needed. Older pages still load by first
receipt. Choose a source chip to isolate one installation and binding.
The saved filter keeps a scoped digest of the source. Hiding successful
webhooks changes only this view.

## Connecting a service

In Patchbay, select the sender and direction. Copy the inbound URL into the
service. If it issues a secret only after registering that URL, replace the
temporary key in the last step. Key approval only confirms local storage.
For automatic Linear registration the host supplies the key directly.

| Sender | Inbound protocol | What to configure |
| --- | --- | --- |
| [GitHub](https://docs.github.com/en/webhooks/webhook-events-and-payloads#delivery-headers), Gitea, Forgejo | `github_v1` | Use the webhook secret for `X-Hub-Signature-256`. A delivery must name its event in `X-GitHub-Event`; the receipt and Keeper evidence carry it as `github_event`, because the body does not say which event it is. The signature covers the body only, so the event name is as trustworthy as the delivery ID. |
| [Vercel](https://vercel.com/docs/headers/request-headers#x-vercel-signature) | `vercel_v1` | Use the Webhook Secret for `X-Vercel-Signature`. The signed event ID distinguishes deployments. This profile only receives events. |
| [Sentry](https://docs.sentry.io/organization/integrations/integration-platform/webhooks/) | `hmac_sha256_v1` | Supply the integration's Client Secret for `Sentry-Hook-Signature`. A delivery ID header takes precedence over a top-level `id`. Nested issue IDs do not name deliveries. |
| Shopify | `hmac_sha256_v1` | Supply the app's Client Secret for `X-Shopify-Hmac-Sha256`. |
| Custom sender | `hmac_sha256_v1` | Share a generated secret with your sender and sign the original body. For outbound deliveries MASC sends `X-Signature-256` and `X-Delivery-Id`. |
| Linear | `linear_v1` | New inbound setups check `webhookTimestamp` within 300 seconds by default. An empty optional tolerance disables this check. |
| Google Forms | `bearer_v1` | Choose 「Google Forms 신청서」 in the trigger wizard and paste the code of its last step into the form. See [Answers of a Google Form](#answers-of-a-google-form). |

For `hmac_sha256_v1` and `bearer_v1`, a delivery ID header takes precedence
over the top-level `id` field. A body ID must be
a nonempty printable ASCII string without spaces.

A request without a delivery ID is a new event each time it arrives. Its
receipt has no delivery ID: `delivery_id` is `null`, and masc does not make
one up for it. A connection that declares
[`event_key`](#tell-repeats-apart-when-the-sender-gives-no-id) is the exception:
its receipt shows `event_key` and a hash of the declared fields as
`delivery_id`. Slack commands and actions with a trigger or action time retain
their identity when the same form is retried.

The Dashboard's test signal is stored as a test signal, not as a delivery. Its
receipt has `"test_signal": true` and no delivery ID. Every test signal is a
new event, and the HTTP reply names only its event ID.

Each new HTTP binding in a dynamic module suggests an unused port. Reusing
an inbound port deliberately shares its cables. Use a separate port for each
tenant if the recipients differ. Verify routing with the first delivery.

### Changes to individual Google Calendar events

In the Patchbay header, open **트리거 · Webhook** and search for **캘린더**.
Choose **Google Calendar 일정별 변경** for a separate, read-only connection.
You can open this wizard before creating a patch.
The existing Apps Script and iPhone recipe still sends the calendar-level signal.
The new recipe reads only the signed-in account's primary calendar. It sends the
account email, calendar and event IDs, status, modification time, start, end,
Google event link and recurring instance identifiers when Google supplies them.
It does not request titles, descriptions, locations, guests or mail. The Keeper
and its model can see the fields sent to the connected port.

1. Connect the Bearer webhook to an inbox. Use a publicly reachable HTTPS
   address. Leave the event key empty so the sender's delivery IDs apply.
2. Create a new, private project at [Apps Script](https://script.google.com/).
   In Project Settings, show `appsscript.json` in the editor. Copy the wizard's
   manifest into that file and its program into `Code.gs`. Use a separate
   project for each account and destination. With a standard Cloud project,
   also [enable the Calendar API](https://developers.google.com/apps-script/guides/services/advanced).
3. In Project Settings, add `MASC_WEBHOOK_TOKEN` to Script Properties. Paste
   the Bearer token there. To rotate it, replace that property.
4. Run `installCalendarEvents` once and review the requested permissions.
   A first pass reads the existing pages without sending them. If installation
   stops before it finishes, run it again. It resumes at the last saved page.
5. Change a test event. Check the receipt for `calendar_event_changed`.
   To stop, remove the `checkCalendarEvents` trigger in this project and
   remove the webhook credential when you no longer need it.

The script asks for changes every five minutes. A delivery can take longer.
The [incremental read](https://developers.google.com/workspace/calendar/api/guides/sync)
returns the state Google has for an event. It can combine several edits.
A cancelled occurrence may have only its ID and the original start. An all-day
event's end date is exclusive. Open the link with an account that can read it.

The script saves each matching receipt ID until its page is complete.
If an answer is lost, it retries the unfinished changes with the same IDs
for unchanged payloads. The Google examples set `Idempotency-Key` to the
body ID so a new proxy request ID does not turn a retry into a new event.
A `calendar_sync_reset` receipt means Google rejected the previous
sync token. Check the calendar for missed changes. The script takes a new
baseline without announcing every old event.

### Answers of a Google Form

A form lets people without a masc account send a request. Choose 「Google Forms
신청서」 in the trigger wizard and wire its port to a Keeper's inbox. The last
step shows a script. In the form editor open More (⋮) → Apps Script, paste the
script, write the titles of the questions to send into `SEND_QUESTIONS`, run
`installTriggers` once and allow it. Each answer is then one event:

```json
{
  "id": "google-form:<response key>:<submission time>",
  "kind": "form_answered",
  "detail": {
    "form": "Repairs",
    "response_key": "<response key>",
    "submitted_at": "2026-12-26T03:00:00.000Z",
    "answers": [{"question": "What is broken?", "answer": "The street light"}]
  }
}
```

- Only the listed questions reach the Keeper and the model it uses. Leave out
  those that ask for a name, a phone number or a mail address. A question that
  you add or rename later stays in the form until you list it.
- `installTriggers` with an empty list stops and shows the titles of the form's
  questions. A listed title that the form does not have stops the script too.
- For a grid question the answer is a list of `{"row": ..., "answer": ...}`.
- The mail address that Google records for the person who answered is not sent.
  Neither is Google's ID of the answer. The response key is a digest of it, so
  an answer that somebody edits later has the same key.
- Anyone with the link can answer, and each answer wakes the Keeper.
- The script sends an answer once. If masc does not take it, the run is marked
  as failed under Executions in Apps Script and the answer stays in the form.
- The token stands in the script. Everyone with edit or view access to the
  form's file can read it.

The Keeper decides what to do with an answer. To collect requests on the Board,
say so in its instructions, for example: "For each `form_answered` event write
one Board post with the name of the form, the answers and the receipt ID."

## Outgoing delivery and recovery

Patchbay makes one request for each event that passes the cable. The request
ID comes from the patch, cable, subject and event. The same event routed
again names the same request, so the action does not run twice.

The executor is chosen when the request is sent, from the installation as it
is declared then. The host sends an action that a webhook port declares. Any
other action goes to the package. Lane takes the request only when the running
instance applies the same declaration revision. The ordinary worker's direct
`send` has no host-granted transport.

Nothing holds a request for a later attempt. The cable's passage record in
Lanes shows what became of each event.

| Passage record | What happened |
| --- | --- |
| `Add-on 이 떠 있지 않음` | No instance of the installation was running, or the chosen one stopped before it took the request. |
| `떠 있는 Add-on 이 둘 이상` | More than one instance of the installation was live, so none was chosen. |
| `받는 쪽이 거절함` | The connection, owner, credential or declaration revision did not match, or the request could not be built. The line carries the reason. |

A request that was not sent or was refused stays closed. Fix the cause, then
let a new event make a new request.

Once Lane owns a receipt, recovery follows the original worker. If that
worker is lost or the server restarts, a `Queued` request becomes
`Failed_before_effect`. A `Running` request without a durable result becomes
`Outcome_unknown`. Neither request is sent to a replacement worker. A
confirmed receipt can finish publishing its completion without another POST.

The receiver gets the Lane request ID as both its signed delivery ID and
`Idempotency-Key`. The host resolves the connection again after DNS
resolution and before signing, and sends only if its authority is unchanged.
An HTTP 2xx response records `Confirmed`.
A known refusal before sending records `Failed_before_effect`. A non-2xx
response or an interrupted HTTP exchange after dispatch records
`Outcome_unknown`. Reconcile that request ID with the receiver before
issuing a fresh operation.

To wake a Keeper after the remote service acknowledges a send, connect
`addon:webhook-demo/webhook.out.action_completed:send` to that Keeper's
inbox. The completion carries the original input through the return cable.
A Keeper that closes its turn without new work can stay idle. A fresh Task
can use the same cable and reach the same Keeper again.

## Connect another plugin

Give the plugin's manifest a named output or exported action and bind those
names in its own installation declaration. For example, an output
`incident` and an action `publish` on installation `monitor` in run `ops`
become `addon:ops/monitor.out.incident` and `addon:ops/monitor.in.act:publish`.
Set `output_id = "incident"` and `action_id = "publish"` on the corresponding
bindings. The authenticated host owns the bound input. Ordinary worker
observations continue to publish the plugin's other outputs.

The package and a complete declaration are available in the repository.
[Webhook package](../../addons/webhook/README.md) · [Lane declaration](../../docs/examples/lane-addons/webhook.toml)
