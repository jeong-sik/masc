# Native MiniMax Responses (experimental)

Use this setup with a build that includes the `minimax_responses` catalog
provider. The native Chat provider `minimax` is a separate protocol identity.
Offline replay and request-contract checks have passed; live MiniMax HTTP,
installed Keeper operation and production compatibility have not been verified.
This guide does not enable a provider or change any running workspace.

## Connect the account and add a step

Use your workspace's `<base-path>/.masc/config/runtime.toml`, through the normal
runtime configuration flow. See the [TOML reference](../RUNTIME-TOML-REFERENCE.md)
and [reload matrix](../TOML-RELOAD-MATRIX.md). Append or merge these tables into
that configuration; this snippet is not a replacement for the existing file.
Leave the orders Keepers use as they are until this model has been verified.

```toml
[providers.minimax_responses]
display-name = "MiniMax Responses (experimental)"
protocol = "openai-compatible-http"
endpoint = "https://api.minimax.io"
request-path = "/v1/responses"

[providers.minimax_responses.credentials]
type = "env"
key = "MINIMAX_API_KEY"

[runtime.services.minimax_responses.models."MiniMax-M3.1-Flash"]
max-context = 1000000
tools-support = true

[runtime.orders.minimax-trial]
steps = [{ service = "minimax_responses", model = "MiniMax-M3.1-Flash", effort = "max" }]
```

`MINIMAX_API_KEY` must be available to the server process, through its service
or shell environment. The TOML stores the variable name, not its secret value.
A key exported in a different terminal is not automatically available to an
already running service. Do not paste the key into this document or commit it.

Keep the provider id `minimax_responses`: the catalog binds that identity to the
native endpoint, required API-key authentication, model capabilities and replay
contract. `model` is the exact model id sent to MiniMax. The catalog does not state
its window, so its table does; no capability override or vendor-name inference is
needed. The new order answers nobody by itself: move a Keeper to it only where you
intend to try this experimental model. Adding the tables does not change the orders
other Keepers use.

## Supported models

The [official Responses schema](https://platform.minimax.io/docs/api-reference/text/api/openapi-responses.json)
directly names `MiniMax-M3` and `MiniMax-M3.1-Flash`. The catalog declares
only those two Responses models. Exact M2 Responses identities remain
unverified; the Chat model list is not a Responses availability list.

| Model | Reasoning control |
| --- | --- |
| `MiniMax-M3.1-Flash` | Always reasons. The example explicitly chooses `max`; the declared depths are `low`, `medium`, `high`, `xhigh`, `max`. Omission leaves the vendor default. `none` and disabling reasoning are refused. |
| `MiniMax-M3` | Non-`none` effort enables reasoning; it does not select a depth. The default is off unless reasoning is enabled explicitly. |

The documented Responses tool selection is `auto`. Required or named-function
selection is not declared. The SDK's typed `None_` selection creates a local
tool-free request rather than sending an undocumented wire `none` value.
This does not establish what the separate Chat endpoint accepts: its
[official guide](https://platform.minimax.io/docs/api-reference/text-openai-api)
and schema do not specify that tool-choice range. The vendor's
[M3 provider verifier](https://github.com/MiniMax-AI/MiniMax-Provider-Verifier/blob/336ccc735f9f13fdfacdacdda8733eb9e2813095/m3_format_check/m3_text_tests.py)
expects `none`, `required` and `auto` from a configurable Chat endpoint. It is
a test specification, not a published result for `api.minimax.io`, and does
not establish M3.1 or named-function support.

Native Responses replay preserves the declared reasoning text across cache and
canonical message persistence, then emits it in the next Responses input.
Reuse only reasoning with the matching producing-source and consuming-request
contract. Changing endpoint/protocol is not permission to reuse opaque reasoning
from a previous source.

## When a trial fails

- An absent `minimax_responses` catalog provider means the build does not carry
  this service. Editing runtime TOML cannot add a missing SDK declaration.
- An unset declared environment variable or unavailable credential is surfaced
  before dispatch; configure the server's environment rather than changing the
  provider identity to bypass authentication.
- Unsupported effort, disabling M3.1 reasoning, required tool choice or named tool
  choice is a contract/admission refusal. Do not add capability overrides to
  make the unsupported request appear valid.
- A vendor HTTP refusal or uncertain dispatched outcome remains an observed
  failure. The offline fixtures are not evidence that a live request succeeded.

To stop using the model, move its Keepers to another order and remove the trial order
on the Models screen, or take its step out of the orders that have it. Then disconnect
the account, or remove its `[providers]` tables and the model's table. Remove the
environment credential from the service if it is no longer needed. Do not delete durable
conversation or replay evidence as a way to stop using a model.

## Evidence and limits

The binding evidence records failed candidates and the corrected 42-case public contract run:
native binding/admission 4, sync replay 16 and SSE replay 22. It includes actual
cache/message-file/serializer assertions, not vendor HTTP or a complete Agent
restart. [Issue #27924](https://github.com/jeong-sik/masc/issues/27924) tracks
Chat tool-choice and model-availability residuals. The sync/SSE/native binding
stack #45978 and this guide are integrated into main.

This guide's TOML was checked for syntax and against the current parser,
catalog and adapter source. It has not been applied to a live workspace or
executed through the Runtime TOML loader. There is no new live-provider,
Dashboard, installation, full-regression or deployment claim.
