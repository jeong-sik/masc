# Connect a webhook to Patchbay

A webhook connection belongs to one installed Lane Add-on. Incoming requests
ring that installation's named output; a cable into its bound action sends an
HTTP request to the configured destination. The payload cannot choose a Keeper,
credential, output port, or destination.

The [Webhook package](../../addons/webhook/README.md) provides `received` and
`send`. Other packages can bind their own declared output and action ports with
the same configuration. This requires a server containing the webhook host
routes and signing adapters, Python 3, and the existing `masc-native-addon-launcher`
installed beside MASC or on PATH. No model credential is needed by the package.

## Install the package

From the source checkout, copy the package and its shared protocol into the
workspace's packages directory. These commands prepare files; they do not build
or restart MASC. Set the workspace path explicitly:

```sh
WEBHOOK_BASE=/absolute/path/to/workspace
WEBHOOK_PACKAGE="$WEBHOOK_BASE/.masc/packages/webhook-0.1.0"
install -d -m 700 "$WEBHOOK_PACKAGE"
install -m 600 addons/webhook/lane.toml addons/webhook/server.py addons/protocol.py "$WEBHOOK_PACKAGE/"
```

The normal Lane package catalog discovers this folder's `lane.toml`. Select it
through the Lane declaration editor or save the following declaration as
`<resolved-config-root>/lane-addons/webhook.toml`. With the default configuration
root, the manifest path below resolves to the installed folder; with an external
configuration root, use the installed manifest's absolute path.

```toml
id = "webhook"
run_id = "webhook-demo"
manifest_path = "../../packages/webhook-0.1.0/lane.toml"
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

Replace the destination with your receiver. It must use HTTPS and contain no
userinfo or fragment. The operator must save this declaration; ordinary Keeper
edits cannot grant operator authority. Normal configuration reconciliation
attaches the worker. Confirm its installation ID, run and applied revision in
Lane Add-ons before sending a request: saved TOML alone does not prove an
attached installation. A disabled, detached, ambiguous or stale installation
cannot resolve its webhook credential.

`[[webhooks]]` is host configuration. It is preserved by the normal declaration
editor and excluded from worker input. Changing its endpoint, identity, port,
protocol, key reference or key bytes changes the connection's authority revision.
A pending operation must match its original revision; it cannot silently move to
the new destination or identity. Keep distinct keys for distinct connections.

## Credentials and identities

For the installation identity above, create private key files at:

```text
<base>/.masc/secrets/lane-webhooks/webhook/incoming/signing
<base>/.masc/secrets/lane-webhooks/webhook/outgoing/signing
```

The incoming file holds the secret agreed with the sender. The outgoing file
holds the secret agreed with the receiver. For `masc_v1`, the file's exact bytes
are the HMAC key, including any newline; generate and transfer them consistently.
For a new installation, prepare the two private directories and copy the exact
agreed key files without printing their contents:

```sh
WEBHOOK_KEYS="$WEBHOOK_BASE/.masc/secrets/lane-webhooks/webhook"
install -d -m 700 "$WEBHOOK_KEYS/incoming" "$WEBHOOK_KEYS/outgoing"
install -m 600 /secure/path/incoming-key "$WEBHOOK_KEYS/incoming/signing"
install -m 600 /secure/path/outgoing-key "$WEBHOOK_KEYS/outgoing/signing"
```

Use an independent randomly generated key for each connection. Do not overwrite
an existing key as a retry procedure: its change invalidates pending authority.
Keys are never
stored in TOML, placed in a payload, or handed to the worker. The host requires
owned private directories and a regular, single-link key file; symlinks and
unreadable files are refused. Keep key files mode `0600` and directories `0700`.

A Keeper-owned installation instead declares:

```toml
identity = { kind = "keeper", keeper = "builder" }
```

This works only when the actual installed Lane has `Keeper_only builder`
ownership and `builder` is an admitted Keeper in the existing authorization
system. Naming a Keeper in TOML does not assign that ownership. Establish it
through the Lane's legitimate source/ownership configuration first. An
installation identity is refused for a Keeper-owned Lane, and one Keeper cannot
use another Keeper's binding.

The key then lives in that Keeper's existing secret root, under:

```text
files/webhooks/<installation-id>/<binding-id>/<secret-name>
```

For example, use the existing Keeper file-secret facility with `scope="keeper"`
and `container_path="/webhooks/webhook/incoming/signing"`. The resolved Keeper
secret root honors the existing secret-root configuration. Shared-secret, process
environment and GitHub/OAuth credentials are not fallback key sources. A normal
host-process worker receives neither these key bytes nor a secret-bearing URL.

## Two cables

Save a Patchbay declaration under `<resolved-config-root>/patches/`, replacing
`receiver` with an existing Keeper. The first cable wakes it on authenticated
input. The second sends a real task-submission event to the outgoing connection:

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

These are event paths, not a polling schedule. An incoming event carries a typed
Addon output reference whose identity is `webhook-demo/webhook:received` and whose
revision binds the signed delivery, original bytes and validated authority. The
host retains the referenced payload; cables do not copy it into every public
wire. Payload fields such as `actor` or `keeper` remain external data.

## Send and inspect an incoming event

POST to:

```text
/api/v1/lane-webhooks/webhook/incoming
```

For `protocol="masc_v1"`, send UTF-8 JSON containing `delivery_id` and `payload`:

```json
{"delivery_id":"sender-event-42","payload":{"status":"ready"}}
```

Set `Content-Type: application/json` and `X-MASC-Signature: sha256=<lowercase hex>`.
The signature is HMAC-SHA256 over the **exact request body bytes**, using the
connection's key. Sign the delivery ID inside the body together with the payload;
an unsigned header is not its event identity. Do not parse and reserialize a body
after signing it. This is the MASC wire format, not a claim of compatibility with
all providers' webhook formats.

A successful durable acceptance returns HTTP 202 with
`{"event_id":"webhook:<sha256>","state":"retained"}`. Retrying the same delivery
returns `already_retained`; a conflicting reuse of its delivery identity returns
409. Acceptance proves durable host custody, not that the Keeper has completed a
turn. The host recovers retained ingress into the engine after restart.

Read the actual receipt using the normal authenticated HTTP session:

```text
GET /api/v1/lane-webhook-receipts/<event_id>
```

The operator, the original scoped Keeper, or an actually wired recipient can
read it. It includes the original delivery ID, protocol, installation/output,
validated identity, authority revision, body digest and payload. Fusion resolves
the same retained Addon output reference.

## Standard Webhooks

Use `protocol="standard_v1"` for the symmetric v1 format from
[Standard Webhooks](https://github.com/standard-webhooks/standard-webhooks/blob/main/spec/standard-webhooks.md).
For an inbound connection, also set an explicit positive
`timestamp_tolerance_seconds`, according to the sender's clock/replay agreement.
For example:

```toml
protocol = "standard_v1"
timestamp_tolerance_seconds = 300
```

The key file contains `whsec_` followed by canonical standard Base64 encoding of
24–64 random key bytes, as required by the symmetric v1 contract;
one final newline is accepted. Standard v1 authenticates the `webhook-id`,
`webhook-timestamp` and exact body with the `webhook-signature` header. The host
adapter validates this framing and the configured tolerance. Outbound connections
and MASC connections reject `timestamp_tolerance_seconds`. Changing protocol
also changes authority; it does not reinterpret previously retained deliveries.

## Outbound results and recovery

The bound `send` action retains the existing Lane request identity. The host
uses it as the receiver's delivery ID and HTTP `Idempotency-Key`, and sends the
original source event identity, revision and typed references using the selected
protocol. The receiver should preserve that identity across repeated delivery.

HTTP 2xx records `Confirmed` as HTTP acceptance; it does not prove downstream
business completion. A known refusal before an external effect records
`Failed_before_effect`. An uncertain HTTP result or a non-2xx response records
`Outcome_unknown`; it is not automatically POSTed again. Retained work that has
not begun an HTTP call can recover only against the original binding authority.
A crash after dispatch cannot be treated as proof that nothing happened.
Inspect the Lane action receipt before deciding what the receiving system needs.
Generic Lane Act calls to a bound webhook action are refused before HTTP: the
transport requires its typed native source receipt. Direct worker `send` calls
also do not bypass this host path and report failure before effect.

## Use another package

The connection format is not tied to package ID `webhook`. A compatible custom
manifest may declare `[world.outputs.events]` and `[world.actions] tool="publish"`
(or a declared exported tool). In its normal installation declaration, set
`manifest_path` to that manifest, `output_id="events"`, and
`action_id="publish"`. Keep the same explicit protocol, identity and dedicated
key configuration. Use its actual run/installation in cable addresses. Unknown
ports and multiple outbound connections for one action are rejected.

The package still owns its ordinary worker behavior; host bindings own the
explicitly bound webhook transport. Custom manifests cannot request arbitrary
host secrets or use incoming payload names as authority.

## Verification targets

The focused suites are `test_lane_webhook_binding` (configuration, authority and
keys), `addons/tests/test_webhook.py` (actual stdio package contract),
`test_patchbay_runtime`'s `webhook` group (signed ingress, durable custody and
Keeper carry), and `test_patchbay_addon_act`'s `webhook delivery` group (HTTP
submission and receipt recovery). The wire adapter has its own focused tests.
These are verification targets; this guide does not claim they have run on a
particular head or that a production installation has been exercised.
