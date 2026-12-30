(** The order a walk calls its candidates in: an assignment's lane under quota and backpressure, and the lane a failed turn left for the next one to resume. *)

(** The order {!resumed_runtime_lane} fixed for the walk that resumes a hint,
    head first. A hint a walk recorded, or one restored from disk, is
    [Not_resumed]. *)
type resumed_order =
  | Not_resumed
  | Resumed of
      { head : string
      ; rest : string list
      }

type retry_pacing =
  | Follow_standing
  | Stall_before_retry
  | Stalled_handoff

(** Where the next walk of a failed turn starts. A walk that cannot retry the
    turn's input on its next candidate records the candidates of the chain it
    had not tried ([next_runtime_id], then [later_runtime_ids]) and the runtime
    whose failure ended it. [failure] is that runtime's error; the hint of a
    heartbeat turn keeps the fence of the turn around it
    ({!deferred_lane_opens_a_turn}). The next turn walks
    {!resumed_runtime_lane} of it, not the suffix alone; [resumed] holds that
    walk's order once it is fixed, and it is not part of the hint. *)
type deferred_runtime_lane =
  { assignment_id : string
  ; failed_runtime_id : string
  ; next_runtime_id : string
  ; later_runtime_ids : string list
  ; failure : Agent_core.Error.t
  ; resumed : resumed_order
  ; retry_pacing : retry_pacing
    (** [Stall_before_retry] repeats an interrupted walk, even if candidate
        ordering changes. Only [Stalled_handoff] names untried candidates
        that may proceed immediately. The stored [not_before] carries the
        decision across a restart. *)
  ; stated_paths : Runtime_candidate_standing.stated_path list
    (** Paths held by a check or by a provider date, including siblings
        of an interrupted count. Restored hints have no live observations. *)
  }

(** What a candidate of the walk that resumes a hint is to the chain of turns
    the hint belongs to. [Untried]: the hint names it, so no turn of the chain
    attempted it (for a chat operation resumed on the path it failed on, the
    hint names that path). [Retry_of_tried]: a lane candidate the hint does not
    name. [Failed_last]: the runtime whose failure recorded the hint. Every
    candidate of a walk that resumes no hint is [Untried]. *)
type resumed_member =
  | Untried
  | Retry_of_tried
  | Failed_last

val deferred_runtime_ids : deferred_runtime_lane -> string list
(** The suffix the lane names: [next_runtime_id], then [later_runtime_ids]. *)

val resumed_runtime_lane :
  ?keeper_name:string ->
  spill:Runtime.spill ->
  now:float ->
  deferred_runtime_lane ->
  deferred_runtime_lane
(** The hint with the order of the walk that resumes it fixed in [resumed]:
    its [Untried] candidates, then the [Retry_of_tried] ones in the order the
    assignment's current lane walks them (rotated for [keeper_name] on a
    [spread_by_keeper] lane, followed by the spare candidates
    {!Runtime.lane_walk} admits for [spill]), then the [Failed_last] runtime,
    all ordered by
    the quota and backpressure demotion that orders the rest of every walk.
    The hint fields are kept as they are. When an operator Keeper's
    assignment resolves, only candidates still in that walk can run.
    Call once before building
    pre-dispatch execution so prompt shaping and dispatch consume the same
    selected runtime. Resuming a resumed lane orders its hint again. *)

val resumed_walk_ids : deferred_runtime_lane -> string list
(** The candidates the walk that resumes the hint dispatches, head first: the
    order {!resumed_runtime_lane} fixed, or, before that, the same candidates
    without the demotion. *)

val resumed_head : deferred_runtime_lane -> string
(** The head of {!resumed_walk_ids}: the runtime a turn resuming the hint
    dispatches first and shapes its request for. *)

val deferred_lane_opens_a_turn : deferred_runtime_lane -> bool
(** Whether the hint is itself a reason for the next turn. It is when nothing of
    the turn that recorded it could happen twice
    ({!Runtime_walk_laws.nothing_to_repeat}): that turn's input is unfinished.
    A hint that a fence left says only with whom the next turn starts. A queued
    row, a schedule or the periodic clock has to open that turn. *)

(** The candidates a fresh walk of an assignment dispatches, in [order]: the
    lane [declared] (cyclically rotated per Keeper when the lane declares
    [order = "spread_by_keeper"]), with the spare candidates
    {!Runtime.lane_walk} admits for the walk's [spill] after the lane's in
    both, then quota and backpressure demotion, which
    moves a resting or exhausted candidate behind its siblings and excludes
    none. Nothing else reorders it: a success leaves no preference behind, so
    the cycle after a failover starts from that Keeper's entry candidate again.
    The walk may still replace the head for an input modality it cannot take.
    A turn that failed and deferred its input walks {!resumed_walk_ids}
    instead. The suffix it deferred only says where that walk starts: the
    candidates after the one that failed, or, for a chat operation with no
    untried candidate left when it failed after saving tool results, that
    candidate again. The walk goes on through the rest of the lane, the
    runtime that failed placed after the others (demotion still orders all of
    them), so the walk's last candidate is the end of the lane rather than the
    end of the suffix. A resumed walk that stops before the end of the lane
    defers only the [Untried] candidates it did not reach, and nothing when it
    reached none of them, so each suffix of a chain of deferred turns names
    fewer candidates than the one before and the chain ends. *)
type walk_order =
  { lane_id : string
  ; declared : string list
  ; order : string list
  }

(** Why a fresh walk would not dispatch the assignment at all, as
    [run_named] refuses it. *)
type assignment_refusal =
  | Assignment_missing  (** No order has the name, and no runtime the id. *)

val assignment_refusal_to_string : assignment_refusal -> string

val rate_limit_rest_sec : retry_after:float option -> float
(** The Keeper retry interval after a rate refusal. The path itself
    becomes callable at a shorter provider deadline. *)

val assignment_walk_order :
  now:float ->
  walk:Keeper_walk_owner.walk_start ->
  spill:Runtime.spill ->
  string ->
  (walk_order, assignment_refusal) result

val first_request_head :
  now:float -> walk:Keeper_walk_owner.walk_start -> spill:Runtime.spill ->
  model_choice:Keeper_model_choice.t option -> string -> string option
(** The expected first candidate for prompt reuse. A missing or stale route
    provides no basis. Admission is rechecked when the turn actually runs. *)

val equal_deferred_runtime_lane :
  deferred_runtime_lane -> deferred_runtime_lane -> bool

val restore_deferred_runtime_lane :
  assignment_id:string ->
  failed_runtime_id:string ->
  next_runtime_id:string ->
  later_runtime_ids:string list ->
  failure:Agent_core.Error.t ->
  deferred_runtime_lane
(** Rebuild a lane suffix from the strict durable checkpoint owned by MASC.
    Runtime ids remain frozen; no current runtime-table lookup or compatibility
    fallback occurs at this boundary. *)

val resumed_member : deferred_runtime_lane -> string -> resumed_member

val keeper_walk : Runtime_candidate_standing.walk_start -> Runtime_candidate_standing.policy

val quota_ordered_runtime_ids :
  now:float -> walk:Runtime_candidate_standing.walk_start -> string list -> string list
