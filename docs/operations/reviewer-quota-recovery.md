# Reviewer quota recovery

A Keeper whose order has one step, answered by one account, has nowhere to go when
that account is quota-blocked. An active lifecycle or a successful account probe
does not establish that its pending reviews are being completed.

A recovery audit must capture timestamped health and attempt evidence before
claiming queue counts, provider refusals or the absence of a next step.
Keep runnable events, paused/dead-owner events and completion-authority Tasks
as separate queues. A successful account probe is not durable queue progress.

## Configure an alternative

An order with steps of several services gives a Keeper somewhere to go when one
account is out. It does not supply credentials or guarantee provider
availability, and making one changes neither the default order nor any Keeper's
assignment.

1. Read `/health?full=1` and confirm `paths.effective_base_path` and
   `paths.effective_masc_root`. Open the **Models** screen. Note the order the Keeper
   uses now for rollback.
2. Look at the steps of that order, and at the account that answers each. Check the
   accounts, credentials, native-tool permissions and sandbox compatibility in
   the actual workspace.
3. On the same screen, make an order with
   steps of services on separate providers that the workspace has an account of:

   ```toml
   [runtime.orders.review]
   steps = [
     { service = "codex", model = "gpt-6.3-astra", effort = "high" },
     { service = "glm-coding", model = "glm-5.4" },
     { service = "antigravity", model = "gemini-3.8-flash-high" },
   ]
   ```

4. Move the intended Keeper to that order. Keep unrelated assignments, internal jobs
   and accounts intact. The screen then shows the order and which step answers the
   Keeper. Do not overwrite the live TOML with the repository seed.

   ```toml
   [runtime.assignments]
   # The line the move writes.
   reviewer = "review"
   ```

5. Before waiting for a scheduled turn, inspect the target Keeper's lifecycle
   and owner fiber. Another order does not resume a paused Keeper or
   create a missing owner. Use the separate lifecycle resume/recovery action
   appropriate to the recorded state, then confirm the owner is runnable.
   Preserve the original pending event and resolve any unknown outward effect
   before permitting another dispatch.
6. Inspect the next naturally scheduled turn's attempt/runtime evidence and the
   original event's durable acknowledgment. Do not claim recovery from a saved
   assignment or an account/read probe alone. A completed review must still
   satisfy current-head independent review rules.

The existing failure/effect policy determines whether the next step may be
called. A timeout after turn dispatch with an unknown outward effect
requires resolving the original attempt; another step is not permission to
repeat it. Do not delete events, advance Librarian progress or mark Tasks Done
to make an outage disappear. Rollback moves the Keeper back to the order it had and
removes the new one. An order that `[runtime].default`, `[runtime].spare`, a Keeper or
a Fusion seat still names is not removed: the refusal lists who names it. If the
default was changed to this order, set it back first.

## Verify the separate judgment lane

The order of a Keeper does not configure `verifier_exact`, the internal job that checks
finished work. For pending completion-authority Tasks, inspect the steps that job calls
(its own, or those of the default order), account availability and durable verification
IDs separately. Keep the existing IDs through retries and require a durable verdict
before claiming completion. The model of this job has to take tools and a system
prompt. At Codex it needs codex-cli 0.179.0 or later.

A review that every account refused asks again by itself only when one serves
again with time: a provider that said when it accepts requests again, or a
transient failure. For the others, repair an account or a step and then save the
settings, sign in to the account through MASC, or restart the server. Each
of these asks every awaiting review without a verdict again. MASC does not see
credit added at the provider's own site or a key file edited by hand, so one of
the three is still needed after either.

Any save through the running server counts, whatever it changed: from the
dashboard or with `masc config set`. An edit of `runtime.toml` in an editor does
not.

## Follow-up boundaries

A step on another service gives the Keeper somewhere to go; it does not
implement structured Antigravity quota detection or consume the live backlog.
Those remain tracked by [#39696](https://github.com/jeong-sik/masc/issues/39696)
and [#39190](https://github.com/jeong-sik/masc/issues/39190). Do not classify quota
from substrings of human-readable error messages. Preserve provider-reported
reset and typed failure evidence when extending those paths.
