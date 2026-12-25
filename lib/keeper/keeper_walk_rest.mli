(** When a walk may call a candidate again: how long a path, a lane or an assignment rests, and when a failed turn is dispatched next. *)

(** Who set the time a path's rest ends. [Stated_by_provider]: a usable
    Retry-After, or a quota reset the provider stated in a refusal or a usage
    read. [Bounded_by_masc]: a rest the provider gave no end, which MASC ends
    at its throttle floor or hard-quota fallback cap. *)
type release_basis =
  | Stated_by_provider
  | Bounded_by_masc

val release_basis_to_wire : release_basis -> string
(** ["stated_by_provider"] or ["bounded_by_masc"], the spelling the roster
    row and the next-request forecast send. *)

val release_basis_of_wire : string -> release_basis option
(** The inverse of {!release_basis_to_wire}, read through the same
    spellings; [None] for any other string. *)

val walk_rest_serving_wire : string
(** The [status] the roster row's [runtime_path_rest] gives a
    {!Walk_head_serving} walk. The server writes it and the TUI reads it. *)

val walk_rest_resting_wire : string
(** The [status] the roster row's [runtime_path_rest] gives a
    {!Walk_waits_until} walk. The server writes it and the TUI reads it. *)

(** Whether one runtime path is resting at a given instant
    (RFC-provider-path-rest §3.3). Read from the 429 candidate observation and
    the quota window; a failed attempt is no rest. At
    [release_at] the walk order moves the path ahead of the paths still told
    to rest; a failed attempt the path also holds keeps it behind the paths
    with no evidence. [release_basis] is who set the latest rest on the path,
    the one [release_at] reads. An id the runtime table cannot resolve is
    serving. *)
type path_rest =
  | Path_serving
  | Path_resting of
      { release_at : float
      ; release_basis : release_basis
      }

val path_rest : now:float -> string -> path_rest

(** What a walk dispatches first. [Walk_head_serving]: the head in walk order
    is not resting and takes the input. [Walk_waits_until]: the head rests; the
    wait ends at the head's release, or at an earlier release of a later path,
    which the walk order promotes at that moment. [resting_runtime_id] owns
    that release and [release_basis] is who set it on that path. *)
type walk_rest =
  | Walk_head_serving of { runtime_id : string }
  | Walk_waits_until of
      { release_at : float
      ; release_basis : release_basis
      ; resting_runtime_id : string
      }

(** The rest of the walk a turn resuming a deferred suffix dispatches
    ({!Keeper_walk_order.resumed_runtime_lane}). A resting suffix path does not hold the turn
    while a lane candidate that was not told to rest can take it. *)
val deferred_lane_rest :
  ?keeper_name:string -> spill:Runtime.spill -> now:float -> Keeper_walk_order.deferred_runtime_lane -> walk_rest

(** The next path or release for this resolved lane, with the same rotation
    and quota ordering as {!assignment_walk_rest}. An empty lane gives [None]. *)
val resolved_lane_walk_rest :
  ?keeper_name:string -> spill:Runtime.spill -> now:float -> Runtime_lane.t -> walk_rest option

(** A fresh walk of an assignment, ordered as a turn without a deferred suffix
    orders it: {!Keeper_walk_order.assignment_walk_order}'s head and its rest. When [keeper_name]
    is supplied, a [spread_by_keeper] lane rotates to that Keeper's entry
    candidate before checking rest. With [Operator_keeper_spill] the spare
    candidates {!Runtime.lane_walk} admits follow the lane's, as they do in
    the turn's walk. *)
val assignment_walk_rest :
  ?keeper_name:string -> spill:Runtime.spill -> now:float -> string -> walk_rest

val assignment_next_dated_release : now:float -> spill:Runtime.spill -> string -> float option
(** The earliest time after [now] at which a rest on the assignment's fresh
    walk ends, if any. {!assignment_walk_rest} can change at that time with no
    write. *)

(** The next dispatch after a failed turn (RFC-provider-path-rest §3.1),
    shared by the heartbeat cycle and the chat lane's deferred retry.
    A deferred suffix dispatches now when the head of its resumed walk
    serves, else waits as {!deferred_lane_rest} says. A suffix that opens no
    turn ({!Keeper_walk_order.deferred_lane_opens_a_turn}) returns [None] while that head serves.
    Without a suffix a multi-candidate assignment uses its fresh walk's rest:
    a serving head returns [None] (ordinary cadence), while a resting head
    waits for that walk's release. A walk of one candidate, with no spare
    candidate joined, or an unresolved assignment also retains the failed
    response's own rest. When available,
    [failure_release_at] is its original deadline. An elapsed response
    gives a zero-duration wait unless the path still rests. Every other failure without a
    suffix reads its fresh walk's rest the same way, without a rest of its
    own: [None] while the head serves. An effect fence ends a turn as
    [Exhausted_visible_alive] even when its attempt was refused for a
    provider-stated quota, and the walk still holds that path's rest. *)
type wait_basis =
  | Failure_response
  | Observed_path_rest
  | Retry_floor of
      { candidate : Runtime_candidate_backpressure.candidate
      ; noted_at : float
      ; floor : float
      }
  | Stated_walk_wait of Runtime_candidate_standing.stated_path list
(** Whether a wait has only the failed response as evidence, a path rest
    observed while choosing the next dispatch, or a walk whose every candidate
    was inside a provider-stated wait so no provider call was made
    (RFC-provider-path-rest §6.1, K3). [Observed_path_rest] can be invalidated
    by another execution succeeding before sleep starts. [Retry_floor]
    additionally distinguishes a shorter hint expiring from a successful
    recovery. [Failure_response] breaks sleep only on a dispatch edit.
    [Stated_walk_wait] also rechecks the captured paths. It never
    consults a serving sibling outside the original narrowed walk. *)

type next_dispatch =
  | Dispatch_now of { runtime_id : string }
  | Wait_until of
      { release_at : float
      ; waiting_on : string
      ; basis : wait_basis
      }

val next_dispatch_after_failure :
  ?stated_paths:Runtime_candidate_standing.stated_path list ->
  ?keeper_name:string ->
  ?failure_release_at:float ->
  spill:Runtime.spill ->
  now:float ->
  route:Keeper_runtime_failure_route.route ->
  assignment_id:string ->
  Keeper_walk_order.deferred_runtime_lane option ->
  next_dispatch option

(** A Keeper resting on a provider's own dated quota refusal: no dispatch
    until [release_at], and [waiting_on] names the runtime or assignment whose
    release that is. [basis] is the wait's evidence, as in
    {!next_dispatch}. *)
type provider_rest =
  { release_at : float
  ; waiting_on : string
  ; basis : wait_basis
  }

val stated_walk_rest :
  ?stated_paths:Runtime_candidate_standing.stated_path list ->
  now:float ->
  waiting_on:string ->
  release_at:float ->
  Keeper_walk_order.deferred_runtime_lane option ->
  provider_rest
(** The release of a walk that made no provider call. A report during
    finalization can change the releasing path. An already released walk
    names that path with [release_at = now] for turn accounting. *)

val provider_rest_of_failure :
  ?stated_paths:Runtime_candidate_standing.stated_path list ->
  ?failure_release_at:float ->
  spill:Runtime.spill ->
  now:float ->
  route:Keeper_runtime_failure_route.route ->
  assignment_id:string ->
  Keeper_walk_order.deferred_runtime_lane option ->
  provider_rest option
(** [Some] when the failed turn's route is
    [Wait_for_stated_release { release_at; waiting_on }] (RFC-provider-path-rest
    §6.1, K3: returns that release directly with basis [Stated_walk_wait]
    while [now < release_at] without re-reading the wider assignment walk, and
    [None] once [release_at] has elapsed), or when the route is
    [Retry_after_observed { retry_class = Hard_quota; retry_after }] with a
    usable [retry_after]
    ({!Keeper_runtime_failure_route.usable_retry_after}), and
    {!next_dispatch_after_failure} waits. The rest carries that wait.

    [None] for a quota refusal with no stated time (an account out of
    credit needs an operator), for every other retry class, rotation and
    terminal class, and when the next dispatch does not wait. [Rate_limited]
    is [None] too: a throttle that keeps stating a short wait would rest the
    Keeper forever with no failure on record (#31958). An attempt that
    attempted a tool effect, or could not observe one, is fenced and routes
    as [Exhausted_visible_alive], so it is [None]. *)

val seat_contention_rest_of_failure :
  now:float ->
  error:Agent_core.Error.t ->
  assignment_id:string ->
  Keeper_walk_order.deferred_runtime_lane option ->
  provider_rest option
(** Non-fault contention backoff for autonomous keepalive when the lane
    exhausted its final candidate solely on {!Keeper_provider_refusal.Account_busy}
    after bounded FIFO admission timed out (and no deferred lane suffix
    remains). Returns [Some] short bounded {!provider_rest} so healthy Keepers
    sharing one person seat back off cleanly without incrementing crash streaks. *)

val runtime_path_rest : now:float -> Runtime_instance.t -> path_rest

val quota_deadline :
  observed_at:Float.t -> quota_reset_at:Float.t option -> float option -> Float.t option
(** When the refused account is called again: the date the provider stated, if
    it is still to come, and otherwise the wait it stated. [None] if it stated
    neither. *)

val failure_deadline :
  observed_at:Float.t -> quota_reset_at:Float.t option -> Keeper_runtime_failure_route.route ->
  Float.t option
