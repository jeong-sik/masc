(** Judging what the walk over the lane's slots returned: matching the
    receipt and provenance of an HTTP summary, validating an HTTP or CLI
    summary, delivering a valid one, and settling the entry when no slot
    answers or the walk stops. [Hitl_summary_worker] includes this
    module. *)

open Keeper_approval_queue_rules_types
open Hitl_summary_flow_prepare
open Hitl_summary_exact_queue

type semantic_rejection =
  | Semantic_provenance_mismatch
  | Semantic_domain_invalid of string

val validate_success :
  prepared_flow ->
  Agent_core.Exact_output.flow_success ->
  (hitl_context_summary,
   semantic_rejection)
  Agent_core.Exact_output.semantic_verdict

val validate_cli_answer :
  prepared_flow ->
  call_id:string ->
  Yojson.Safe.t ->
  (hitl_context_summary, semantic_rejection) result
(** Read a CLI slot's JSON value as the summary of the visit bound as
    [call_id]. *)

val commit_summary :
  queue_ops:exact_queue_ops ->
  prepared_flow ->
  on_summary:(hitl_context_summary -> unit) ->
  answered_by:Exact_lane_walk.kind ->
  exact_identity ->
  hitl_context_summary -> unit
(** Complete the attempt bound as the identity with the summary, and deliver
    it only after the completion is fsynced. *)

val handle_validated_success :
  queue_ops:exact_queue_ops ->
  prepared_flow ->
  on_summary:(hitl_context_summary -> unit) ->
  Agent_core.Exact_output.flow_success ->
  hitl_context_summary -> unit
(** {!commit_summary} for the HTTP slot that answered. *)

val handle_semantic_exhaustion :
  queue_ops:exact_queue_ops ->
  prepared_flow ->
  semantic_rejection Agent_core.Exact_output.semantic_rejection_trace -> unit

val handle_flow_error :
  queue_ops:exact_queue_ops ->
  prepared_flow ->
  flow_callback_error
  Agent_core.Exact_output.flow_execution_error -> unit

type walk_failure = (semantic_rejection, flow_callback_error) Exact_lane_slots.failure

val handle_exhausted :
  queue_ops:exact_queue_ops ->
  prepared_flow ->
  binding:walk_binding ->
  standing:Exact_lane_walk.standing ->
  (Exact_lane_slots.t, walk_failure) Exact_lane_walk.ruled_out list ->
  unit
(** Settle an entry no slot answered for, by the last slot the walk called
    (RFC exact-lane-walks-one-slot-list 3.4). That slot's own identity is
    quarantined with its failure; a slot that bound none settles the
    identity an earlier slot released. With no identity at all and every
    slot the walk passed resting, the earliest held slot binds one that
    never dispatched and settles as the refusal it stands for
    (RFC-exact-lane-waits-for-a-stated-reset R5). *)

val handle_stopped :
  queue_ops:exact_queue_ops ->
  prepared_flow ->
  (semantic_rejection, flow_callback_error, unit) Exact_lane_slots.stop ->
  unit
(** Settle an entry whose walk stopped on masc's own failure, for an HTTP
    visit and a CLI visit alike (RFC section 3.3 Q1). A bind or release that
    found the approval gone records a resolved source; any other rejection
    raises {!Exact_terminalization_rejected}. *)
