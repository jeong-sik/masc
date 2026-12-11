# Webhook Lane

This package exposes `received` and `send` to Patchbay. The MASC host verifies
incoming signatures, retains their original bytes, and sends outbound HTTP to
the destination explicitly bound to this installation. Keys stay in the host.

The package runs with Python 3 and the existing native Add-on launcher; it needs
no container image. Its worker advertises the normal Lane observation/action
contract. A direct worker `send` returns `failed_before_effect`: only the host's
bound Patchbay action owns the HTTP operation. Worker observations contain no
invented ingress rows; the authenticated receipt reader supplies the actual
input evidence.

See [installation, keys and cable examples](../../docs/guides/lane-webhooks.md)
and the [declaration example](../../docs/examples/lane-addons/webhook.toml).

The focused stdio test is `addons/tests/test_webhook.py`. It copies the documented
standalone layout, lists the actual tools, checks the unbound-send refusal and
rejects input injected through ordinary worker observation. It does not exercise
HTTP, signature verification, the host receipt store, or Keeper delivery.

The `test_lane_addon_native_runtime` OCaml suite also installs these three shipped
files into a temporary package catalog, launches the actual worker, reconciles
an inbound connection, and sends signed HTTP through the host route into a
Keeper carry. It checks retained payload readback and native worker cleanup.
