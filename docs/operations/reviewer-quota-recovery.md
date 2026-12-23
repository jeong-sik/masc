# Reviewer quota recovery

A Keeper assigned directly to one runtime has no alternative candidate when
that account is quota-blocked. An active lifecycle or a successful account probe
does not establish that its pending reviews are being completed.

A recovery audit must capture timestamped health and attempt evidence before
claiming queue counts, provider refusals or the absence of a next runtime.
Keep runnable events, paused/dead-owner events and completion-authority Tasks
as separate queues. A successful account probe is not durable queue progress.

## Configure an alternative

An order with steps of several services gives a Keeper somewhere to go when one
account is out. It does not supply credentials or guarantee provider
availability, and making one changes neither the default order nor any Keeper's
assignment.

1. Read `/health?full=1` and confirm `paths.effective_base_path` and
   `paths.effective_masc_root`. Read the current runtime configuration through
   the runtime configuration surface. Preserve its revision and the old
   assignment for rollback.
2. Inspect the target Keeper's resolved assignment and any order of the same
   name. An order takes precedence over a runtime with that name. Check the
   accounts, credentials, native-tool permissions and sandbox compatibility in
   the actual workspace.
3. Through the dashboard runtime configuration surface, create an order with
   steps of services on separate providers that the workspace has an account of:

   ```toml
   [runtime.orders.review]
   steps = [
     { service = "codex", model = "gpt-6.3-astra", effort = "high" },
     { service = "glm-coding", model = "glm-5.4" },
     { service = "antigravity", model = "gemini-3.8-flash-high" },
   ]
   ```

4. Assign the intended Keeper to that order through the runtime configuration
   surface. Keep unrelated assignments, internal jobs and accounts intact. Read
   back both the order and the assignment after saving. Do not overwrite the live
   TOML with the repository seed.

   ```toml
   [runtime.assignments]
   # Merge this entry into the existing assignment table; do not duplicate it.
   reviewer = "review"
   ```

5. Before waiting for a scheduled turn, inspect the target Keeper's lifecycle
   and owner fiber. A runtime assignment does not resume a paused Keeper or
   create a missing owner. Use the separate lifecycle resume/recovery action
   appropriate to the recorded state, then confirm the owner is runnable.
   Preserve the original pending event and resolve any unknown outward effect
   before permitting another dispatch.
6. Inspect the next naturally scheduled turn's attempt/runtime evidence and the
   original event's durable acknowledgment. Do not claim recovery from a saved
   assignment or an account/read probe alone. A completed review must still
   satisfy current-head independent review rules.

The runtime's existing failure/effect policy determines whether another
candidate may run. A timeout after turn dispatch with an unknown outward effect
requires resolving the original attempt; another candidate is not permission to
repeat it. Do not delete events, advance Librarian progress or mark Tasks Done
to make an outage disappear. Rollback restores the saved assignment and removes
the new order only after confirming that `[runtime].default`, every Keeper
assignment and every Fusion seat no longer references it. If the default route
was changed to this order, restore its captured previous value before removal.
Read back the configuration after each rollback step; an in-use refusal is not
a completed rollback.

## Verify the separate judgment lane

A Keeper's runtime assignment does not configure `verifier_exact`. For pending
completion-authority Tasks, inspect that lane's actual `slots` (HTTP and official-client
ids in one list), account availability and durable verification IDs separately.
Keep the existing IDs through retries and require a durable verdict before
claiming completion. Do not copy general Keeper candidates into HTTP slots:
subscription clients must use the configured official-client channel.

A review that every slot refused asks again by itself only when a slot serves
again with time: a provider that said when it accepts requests again, or a
transient failure. For the others, repair a slot and then save the runtime
configuration, sign in to the account through MASC, or restart the server. Each
of these asks every awaiting review without a verdict again. MASC does not see
credit added at the provider's own site or a key file edited by hand, so one of
the three is still needed after either.

Any save through the running server counts, whatever it changed: from the
dashboard or with `masc config set`. An edit of `runtime.toml` in an editor does
not.

## Follow-up boundaries

This configuration change makes an alternative route available; it does not
implement structured Antigravity quota detection or consume the live backlog.
Those remain tracked by [#39696](https://github.com/jeong-sik/masc/issues/39696)
and [#39190](https://github.com/jeong-sik/masc/issues/39190). Do not classify quota
from substrings of human-readable error messages. Preserve provider-reported
reset and typed failure evidence when extending those paths.
