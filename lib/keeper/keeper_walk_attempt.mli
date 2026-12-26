(** One call of one candidate, and what its answer or its failure says about
    that candidate to every later walk. *)

type t =
  { runtime_id : string
  ; quota_scope : Runtime_quota_window.scope option
  ; backpressure : Runtime_candidate_backpressure.candidate option
  ; started_at : float
  }

(** Read the owner of the attempt before its I/O, so a catalog reload during
    the call does not move the evidence to another account. *)
val start
  :  runtime_id:string
  -> quota_scope:Runtime_quota_window.scope option
  -> backpressure:Runtime_candidate_backpressure.candidate option
  -> t

(** The candidate answered: the evidence that it does not is cleared. *)
val answered : t -> observed_at:float -> unit

type failure =
  { error : Agent_core.Error.t
    (** The attempt's error, or the spent quota that a usage read confirmed
        behind a 403. *)
  ; route : Keeper_runtime_failure_route.route
  ; dispatch : Keeper_attempt_dispatch.t
  ; release_at : float option
    (** When this response's rest ends, a local fallback included. *)
  ; check_wait : float option
    (** The wait that the attempt learned without sending the turn. *)
  }

(** Records what the failure says about the candidate, reads its account's
    usage when the refusal calls for it, and reports the error to [report].

    The report comes after the usage read: that read dates the refusal's rest,
    and an observer before it could not see the date. A turn cancelled during
    the read still reports the attempt's own error, with the rest that was
    recorded before the read, and then ends as cancelled. *)
val settle_failure
  :  t
  -> walk_owner:Keeper_walk_owner.walk_owner
  -> read_usage:(unit -> unit)
  -> report:(dispatch:Keeper_attempt_dispatch.t -> Agent_core.Error.t -> unit)
  -> is_last:bool
  -> composed:Keeper_composed_request.t
  -> dispatch:Keeper_attempt_dispatch.t
  -> observed_at:float
  -> quota_reset_at:float option
  -> Agent_core.Error.t
  -> failure
