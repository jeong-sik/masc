(** What a candidate sends next after its request was refused for size, one step at a time. *)

val is_size_refusal : Agent_core.Error.t -> bool
(** See {!Keeper_context_overflow.is_size_refusal}. *)

val boundary_resend_on : Agent_core.Error.t -> bool
(** The refusals {!turn_boundary_resend_sequence} answers: a typed size
    refusal ([ContextOverflow], [Request_body_refused_by_provider]) and a
    refusal whose reason agent core does not model
    ([Unknown_invalid_request]), which is how live size refusals arrive.
    [is_size_refusal] names only the typed two (#38286). A refusal that was
    not about size is refused again from the boundary, the front held before
    it is given back, and no accepted start at the boundary is recorded; one
    that was leaves atoms the Librarian still reads. *)

val turn_boundary_resend_sequence :
  same_run_retry_authorized:(unit -> bool) ->
  refused_range:(unit -> (Keeper_carried_front.origin * int) option) ->
  turn_start_front:(unit -> Keeper_carried_front.seed option) ->
  held_front:(unit -> Keeper_carried_front.seed option) ->
  restore_front:(Keeper_carried_front.seed option -> unit) ->
  settle_anchor:(Keeper_refusal_compaction.held_front_answer -> unit) ->
  hold_front:(Keeper_carried_front.seed -> unit) ->
  on_turn_start:(Agent_core.Error.t -> Keeper_carried_front.seed -> unit) ->
  attempt:(unit -> ('ok, Agent_core.Error.t) result) ->
  unit ->
  ('ok, Agent_core.Error.t) result
(** The retry policy of a turn with a continuity choice, over an injected
    [attempt] (RFC keeper-context-window-in-tokens §13.4; RFC
    librarian-lifecycle §4.10, rule 1). When [attempt] fails with a refusal
    {!boundary_resend_on} names, [refused_range] reports that the refused range opened on a seed
    ({!Keeper_carried_front.Carried}), the Memory writer's read end
    ({!Keeper_carried_front.Covered}), or an accepted start past it, at its
    first atom, [turn_start_front] names the turn boundary strictly after
    that atom ({!Keeper_carried_front.Turn_start_after_refusal}), and
    [same_run_retry_authorized] holds, the boundary is given to [hold_front]
    as the turn's front, [on_turn_start] is told, and [attempt] runs once
    more; its result is returned as it is. When that second attempt is
    refused for a reason {!is_size_refusal} does not name, [restore_front]
    gets back what [held_front] reported before the hold, so a refusal that
    was not about size leaves the turn's front where it was. [settle_anchor]
    hears the second attempt's {!held_front_answer}, so the summary
    [on_turn_start] prepared commits only when the front stays (#57364).
    Every other failure is returned
    at once, so a candidate that already opens at the held boundary is not
    asked twice. The range is never halved: an accepted boundary request is
    what the ledger records, so the next turn's seed is that boundary. *)

val this_turn_start_resend_sequence :
  same_run_retry_authorized:(unit -> bool) ->
  refused_first_atom:(unit -> int option) ->
  this_turn_front:(unit -> Keeper_carried_front.seed option) ->
  held_front:(unit -> Keeper_carried_front.seed option) ->
  restore_front:(Keeper_carried_front.seed option -> unit) ->
  settle_anchor:(Keeper_refusal_compaction.held_front_answer -> unit) ->
  hold_front:(Keeper_carried_front.seed -> unit) ->
  on_this_turn_start:(Agent_core.Error.t -> Keeper_carried_front.seed -> unit) ->
  first:(unit -> ('ok, Agent_core.Error.t) result) ->
  attempt:(unit -> ('ok, Agent_core.Error.t) result) ->
  unit ->
  ('ok, Agent_core.Error.t) result
(** The last rung of a size refusal (RFC librarian-lifecycle §4.10, rule 8),
    over an injected [first] (the rungs before it) and [attempt]. When
    [first] fails with a refusal {!is_size_refusal} names,
    [same_run_retry_authorized] holds, and [this_turn_front] names where this
    turn began strictly after [refused_first_atom]
    ({!Keeper_carried_front.This_turn_start_after_refusal}), that
    front goes to [hold_front], [on_this_turn_start] is told, and [attempt]
    runs once more;
    its result is returned as it is. When that attempt is refused for a reason
    {!is_size_refusal} does not name, [restore_front] gets back what
    [held_front] reported before the hold. [settle_anchor] hears that
    attempt's {!held_front_answer}. Every other failure of [first] is
    returned at once. *)

val current_turn_demotion_sequence :
  same_run_retry_authorized:(unit -> bool) ->
  demotable:(unit -> int option) ->
  demote:(Agent_core.Error.t -> refused_atom_count:int -> unit) ->
  first:(unit -> ('ok, Agent_core.Error.t) result) ->
  resend:(unit -> ('ok, Agent_core.Error.t) result) ->
  unit ->
  ('ok, Agent_core.Error.t) result
(** An answer to a size refusal, on every continuity (RFC
    keeper-context-window-in-tokens §10.4, §13.9), before
    {!this_turn_start_resend_sequence}. When [first] fails with a
    typed size refusal {!is_size_refusal} names,
    [same_run_retry_authorized] holds, and [demotable] names the refused
    request's atom count because demoting the tool results and bound
    arguments in it would carry fewer bytes, [demote] is told and [resend]
    runs once; its
    result is returned as it is. The range is not narrowed. With nothing to
    demote, and on every other failure, the failure is returned at once. *)

val memory_capacity_retry_sequence :
  same_run_retry_authorized:(unit -> bool) ->
  on_memory_capacity_refusal:Keeper_memory_delivery_reprojection.t ->
  on_projection_failure:(unit -> unit) ->
  attempt:(unit -> ('ok, Agent_core.Error.t) result) -> unit ->
  ('ok, Agent_core.Error.t) result
(** Agent Core memory feedback before any carried-range mutation. Only typed
    window/body capacity refusals and current checkpoint/effect authority permit
    retry. Receipt failure calls [on_projection_failure] so enclosing history
    recovery cannot bypass it. Unchanged memory returns the original refusal. *)

val memory_unchanged : Keeper_memory_delivery_reprojection.t

type front_move =
  | Front_held of { before : Keeper_carried_front.seed option }
  | Front_kept

type demotion_move =
  | Results_demoted
  | Nothing_to_demote

val turn_boundary_step : authorized:(unit -> bool) -> refused_range:(unit -> (Keeper_carried_front.origin * int) option) -> turn_start_front:(unit -> Keeper_carried_front.seed option) -> held_front:(unit -> Keeper_carried_front.seed option) -> hold_front:(Keeper_carried_front.seed -> unit) -> on_turn_start:(Agent_core.Error.t -> Keeper_carried_front.seed -> unit) -> Agent_core.Error.t -> front_move

val current_turn_demotion_step : authorized:(unit -> bool) -> demotable:(unit -> int option) -> demote:(Agent_core.Error.t -> refused_atom_count:int -> unit) -> Agent_core.Error.t -> demotion_move

val this_turn_start_step : authorized:(unit -> bool) -> refused_first_atom:(unit -> int option) -> this_turn_front:(unit -> Keeper_carried_front.seed option) -> held_front:(unit -> Keeper_carried_front.seed option) -> hold_front:(Keeper_carried_front.seed -> unit) -> on_this_turn_start:(Agent_core.Error.t -> Keeper_carried_front.seed -> unit) -> Agent_core.Error.t -> front_move

type history_rungs =
  { refused_range : unit -> (Keeper_carried_front.origin * int) option
  ; turn_start_front : unit -> Keeper_carried_front.seed option
  ; on_turn_start : Agent_core.Error.t -> Keeper_carried_front.seed -> unit
  ; demotable : unit -> int option
  ; demote : Agent_core.Error.t -> refused_atom_count:int -> unit
  ; refused_first_atom : unit -> int option
  ; this_turn_front : unit -> Keeper_carried_front.seed option
  ; on_this_turn_start : Agent_core.Error.t -> Keeper_carried_front.seed -> unit
  }

val history_rungs : Keeper_attempt_context.try_provider_ctx -> state:Keeper_attempt_state.attempt_state -> continuity:Keeper_turn_continuity.continuity -> history_rungs

val in_run_narrower : carrier:('a -> (Keeper_memory_delivery_reprojection.reduction, string) result) -> boundary:('a -> front_move) -> demotion:('a -> demotion_move) -> this_turn:('a -> front_move) -> current_turn_tools_blob:('a -> ('b option, 'c) result) -> current_turn_tools_preview:('a -> ('b option, 'c) result) -> drop_current_turn_rounds:('a -> ('b option, 'c) result) list -> compose:(unit -> ('b, 'c) result) -> ('a -> ('b option, 'c) result) list

val settle_in_run_answer : Keeper_attempt_context.try_provider_ctx -> state:Keeper_attempt_state.attempt_state -> ('a, Agent_core.Error.t) result -> unit

val native_retry_allowed : Keeper_attempt_context.try_provider_ctx -> bool
