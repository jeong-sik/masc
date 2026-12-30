(** What only the run of a turn can tell the records written after it.

    Its callbacks report the walk over the lane's candidates and the answer
    while the turn runs. The execution receipt and the turn record read them
    once it is over. *)

(** A run that a candidate returned. *)
type answer =
  { agent_core_turns : int
  ; selected_model : string option
  ; stop_reason : Runtime_agent.stop_reason
  ; has_text : bool  (** The reply has words, not a blank or a stop. *)
  ; completion : Keeper_execution_receipt.completion_contract_result
      (** What the turn's tools and words show it finished. *)
  ; actionable_signal : Keeper_contract_classifier.actionable_signal option
      (** What the world gave the Keeper to do when the turn began. [None] for
          a turn that was handed no observation. *)
  }

type contact =
  | No_contact_observed
  | Provider_attempt_observed
  | Client_handoff_observed

type facts =
  { answer : answer option
  ; contact : contact
      (** Evidence across the whole candidate walk. A later refusal
          cannot erase an earlier attempt or a confirmed client send. *)
  ; runtime : Runtime_observation.runtime_observation option
      (** The answering candidate's. When none answered, the last one that was
          observed. *)
  ; last_candidate : int option
      (** The 0-based place in the walk of the answering candidate. When none
          answered, the furthest one the walk reached. *)
  ; walk : Keeper_runtime_walk_evidence.t option
      (** [None] when the lane reported nothing. A lane whose candidates all
          wait out a cooldown still reports why it ended. *)
  ; deferred : Keeper_error_classify.degraded_retry option
      (** The lane this turn leaves to a later one. *)
  }

val none : facts

type t

val create : unit -> t
val facts : t -> facts

(** {1 The walk} *)

val candidate_called : t -> index:int -> unit
(** The walk is about to dispatch the candidate at [index]. *)

val candidate_failed :
  t ->
  runtime_id:string ->
  index:int ->
  dispatch:Runtime_attempt_dispatch.t ->
  Agent_core.Error.t ->
  unit
(** The candidate at [index] failed. One that left the runtime catalog is
    never called and is reported only here, so this counts it as reached. *)

val lane_ended : t -> Keeper_lane_walk.lane_terminal_error -> unit
val lane_deferred : t -> Keeper_walk_order.deferred_runtime_lane -> unit
val runtime_observed : t -> Runtime_observation.runtime_observation -> unit

(** {1 The answer} *)

val answered :
  t ->
  has_text:bool ->
  completion:Keeper_execution_receipt.completion_contract_result ->
  actionable_signal:Keeper_contract_classifier.actionable_signal option ->
  Keeper_turn_driver.named_run_result ->
  unit
