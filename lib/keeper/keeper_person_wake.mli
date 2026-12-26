(** Which queue rows open a turn of a Keeper that a person owns.

    Such a turn runs on the owner's Runtime, so a row somebody else caused
    opens none. The turn's admission
    ([Keeper_turn_opening.owner]) refuses a batch with one such
    row whole, and a refused turn acknowledges nothing: the row would hold back
    every row beside it. Whoever reads the queue for work asks the same rule.
    The row stays queued. It joins no batch, asks for no cycle, and does not
    make its Keeper look busy to a group.

    A message and a due schedule are also read outside the queue, and there they
    start no cycle either ([Keeper_world_observation.keeper_cycle_decision]).
    A schedule that a cable joins to the Keeper arrives as that cable's row
    ({!Patchbay_kept_sources.schedule_tick}). *)

val row_opens_a_turn : Keeper_event_queue.stimulus_payload -> bool
(** The first start does, and a Patchbay row whose patch had authority at the
    Keeper: an operator patch, or the owner's own. No other row does
    ({!Patchbay_loop_laws.Tick.opens_on_a_persons_runtime}). *)

val owned_by_a_person : keeper_name:string -> bool
(** Whether the authorization log names a person as the owner. [false] while the
    log cannot be read: no turn of the Keeper is admitted then, so its rows
    wait. *)

val waits_for_a_runtime : keeper_name:string -> bool
(** Whether an active person owns the Keeper and has assigned it no Runtime
    yet. Such a Keeper never takes the operator's default, so it opens no turn
    of its own: every row waits for the first wake after the assignment.
    [false] while the log cannot be read. *)

val opens_a_turn : keeper_name:string -> Keeper_event_queue.stimulus -> bool
(** Whether the row can open a turn of [keeper_name]: {!row_opens_a_turn} where
    a person owns the Keeper, always elsewhere. [opens_a_turn ~keeper_name]
    looks the owner up once, for every row it is then asked about. *)
