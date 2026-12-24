# Exact Lane activity

MASC's internal jobs run on lanes of their own, the Exact lanes. The name comes
from *exact output*, the call most of these jobs make: no tools, and an answer in one
stated JSON form. The [glossary](../spec/00-glossary.md) keeps the two words apart.

Each `[runtime.exact_output_lanes.<job>]` table accepts `enabled`. Omitting the
key means `true`. Set it to `false` to refuse new implicit work while retaining
`steps` and `max_output_tokens`.

```toml
[runtime.exact_output_lanes.librarian_exact]
enabled = false
steps = [{ service = "claude-code", model = "claude-haiku-5-5", effort = "low" }]
```

The step above is an example; keep the ones your deployment has. A job without `steps`
follows the default order once it is on. Turning a job on that nobody can do is
refused: [the reference](../RUNTIME-TOML-REFERENCE.md#6-runtimeexact_output_lanesjob--mascs-own-jobs)
says what an account and a model need. A malformed table stays an error even when the
job is off.

Turn a job on or off on the **Models** screen of the dashboard or the terminal UI,
under **Internal jobs**. The change is saved at once, and the steps stay.

The existing Required lanes, Board Attention and HITL auto-judge, cannot be
disabled. Loading or saving such a declaration is refused. Librarian, Librarian
Memory, Workspace Memory Curator, Verifier and Candle Appraiser are Optional.

An edit of the whole file goes through the revision check, validation and commit
receipt of the TOML editor. A saved file alone does not establish that the
registry was replaced: read the application receipt. Activity is published in
the same immutable registry as the calls of the lane. An off acquisition returns
`Exact_lane_off`; already acquired snapshots remain usable. A Required lane
cannot be disabled through a publication exception or replacement transaction.

Librarian acquires its calls before JEV preflight. Off prevents both a new
JEV judgment and a new full generation; the pending range remains unconsumed.
A pass already in JEV retains its acquired calls for generation fallback
and can finish normally. Verifier refuses new implicit reviews, while an accepted
review retains its declared CLI execution constraint. An explicit single-runtime
evaluator override remains independent of the Verifier lane's activity. The
kind of call an accepted review acquired survives a publication fence and later
declaration changes. This does not freeze a disconnected or changed account
for execution.

TUI and Web observations show `off` separately from unavailable/unconfigured.
What the job calls and retained run evidence remain visible, including accepted
work still finishing. `running_count` describes retained observation coverage,
not an atomic census of all processes. The inventory read never starts or stops
work.

Publishing an
enabled `workspace_memory_curator` declaration wakes the World Memory curator's
parked owner to reconsider retained facts without another memory commit or
manual request. A `librarian_memory` declaration does not wake it. First registry
publication does the same. Work deferred while a configuration replacement
fenced registry access is reconsidered when that fence closes, including a
failed write that leaves the previous registry serving. The owner rereads
current admission, so a failed attempt to enable an off lane cannot run it.
This wake does not establish that model execution or curation succeeded; the
Exact run reading records that outcome.

## Prompt presets

Prompt presets capture and restore lane activity with the steps of each lane;
the autosave records the activity before restoration. Saved preset lane entries
require a Boolean `enabled`. Presets lacking that field are refused explicitly;
recapture the desired state rather than assigning a default to an old snapshot.
