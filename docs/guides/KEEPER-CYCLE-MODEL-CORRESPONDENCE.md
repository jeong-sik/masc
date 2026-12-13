# Keeper turn selection

[Keeper_cycle_laws](../../proofs/keeper_cycle/KeeperCycleLaws.v) decides how
one Keeper opens a turn after stimulus intake.
[Keeper_world_observation](../../lib/keeper/keeper_world_observation.ml)
calls the extracted `separate` and `decide`. A decision records one primary
channel and an ordered list of reasons. For example, a mention can open a
`Reactive` turn that also serves a due schedule. The turn pulse then reports
`Reacted` and the prompt includes `Scheduled_automation_due`.

## Which work may open a turn?

| Input | Effect |
| --- | --- |
| Paused | Skip the turn, even with queued work. |
| Enabled reaction | Keep the first trigger and the remaining triggers in order. Include backlog on a proactive periodic boundary. |
| Due schedule | A queue occurrence or a positive store count adds one schedule duty. Either suffices, including when reactions and spontaneous work are disabled. |
| Deferred runtime suffix | Resume unfinished work even before the periodic boundary. Preserve the separate periodic flag. |
| Approved Task | Carry on an eligible turn. With spontaneous work disabled it may still open the turn at a periodic boundary. |
| Periodic boundary | With autonomy enabled, open the turn even with no backlog. |

[Composition.v](../../proofs/keeper_cycle/Composition.v) relates the
`keeper_heartbeat` wake table to these decisions. A scheduled stimulus has
policy `Now` for every sender. After admission it contributes exactly one
duty to a running turn, including when several occurrences are ready. This
coalesces a reason only. Queue rows retain their individual identities.
An approval has policy `Carry` for both kinds of completion authority.

## Boundaries of the proof

The adapter reads scope, board, lifecycle flags and the scheduler. It maps
typed queue events to reasons and supplies the ordered reaction list, the
backlog counts and the time since the previous autonomous turn. The proof
takes these observations as input. It permits repeated reactive triggers.
A decision alone gives no evidence of delivery, acknowledgement or model
output.

[Lifecycle cases](../../test/test_keeper_lifecycle_global_gate.ml) check
the channel, run or skip reasons, presence of the age and pulse cause over
all combinations of four wake cases and seven flags. The flags represent
pause, reaction, autonomy, mention, queued schedule, observed schedule and
approval. [Queue cases](../../test/test_keeper_scheduled_stimulus_channel.ml)
exercise repeated schedule signals and an accompanying mention.
See [Rocq verification](ROCQ-VERIFICATION.md) for how to check the proof
sources and their extracted OCaml modules.
