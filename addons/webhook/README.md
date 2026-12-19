# Webhook Lane

This package adds `out.received` and `in.act:send` to an installed Add-on in
Patchbay. Connect the output to a Keeper to deliver signed input. Connect a Task
or Goal output to the action to send its event ID and typed references to an
HTTPS receiver. The host holds the signing keys, retains the incoming bytes
and records the outbound response.

MASC carries this package; its worker is `masc-addon-worker webhook`
(`lib/webhook_worker`), run by the native Add-on launcher. It advertises the
standard Lane observation and action tools. A direct worker call to `send`
returns `failed_before_effect`. The configured Patchbay action authorizes the
HTTP delivery.

Declare it with `package = "webhook"`, choose an installation or Keeper
identity, provision the keys and save the cables. [Setup and wiring](../../docs/guides/lane-webhooks.md)
· [Example installation](../../docs/examples/lane-addons/webhook.toml)

The `test_webhook_worker` suite checks tool discovery and direct worker
behavior over stdio. The `test_lane_addon_native_runtime` suite writes the
carried package, starts the worker beside the test executable, sends a signed
request to the host route and checks that the route retains it.
