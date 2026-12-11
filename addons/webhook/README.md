# Webhook Lane

This package adds `out.received` and `in.act:send` to an installed Add-on in
Patchbay. Connect the output to a Keeper to deliver signed input. Connect a Task
or Goal output to the action to send its event ID and typed references to an
HTTPS receiver. The host holds the signing keys, retains the incoming bytes
and records the outbound response.

The worker runs under Python 3 and the native Add-on launcher. It advertises
the standard Lane observation and action tools. A direct worker call to
`send` returns `failed_before_effect`. The configured Patchbay action
authorizes the HTTP delivery.

Install the package, choose an installation or Keeper identity, provision the
keys and save the cables. [Setup and wiring](../../docs/guides/lane-webhooks.md)
· [Example installation](../../docs/examples/lane-addons/webhook.toml)

The stdio suite `addons/tests/test_webhook.py` checks tool discovery and direct
worker behavior. The `test_lane_addon_native_runtime` suite installs the
bundled files, starts the worker, sends a signed request to the host route and
checks the receiving Keeper’s carry and payload.
