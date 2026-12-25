(** The delivery of a committed resolution to its keeper in
    [Keeper_approval_queue].

    [commit_keeper_approval_resolution] enqueues the resolution for the
    keeper durably. A keeper that does not exist is returned as
    [Hitl_recipient_absent] without a failure record; any other failure is
    counted and logged by [record_resolution_delivery_failure].
    [deliver_resolution] commits the resolution of an entry through the
    continuation channel of that entry and translates the decision with
    [hitl_resolution_decision_of_approval_decision].
    [signal_resolution_after_commit] asks the registry to wake the keeper,
    counts the outcome, and counts and logs any failure other than a
    cancellation.
    [ensure_resolution_chat_projection], [ensure_replay_chat_projection] and
    [continuation_settled_chat_projection_present] are the functions of the
    same names in [Keeper_approval_queue_projection].
    [settled_continuation_readiness] answers [Continuation_ready None] for a
    rejection. For an approval it asks [Approved_effect_laws.after_the_turn].
    The call of a host needs its durable result. The approval of a call that
    the Keeper makes itself ends with the work of the turn that was told of
    it, whether the call was made, skipped or replaced by another one; closing
    it does not report an effect. [keep_unused] says that a later turn can
    still make the call ([Approved_effect_laws.keeps_unused]), and then an
    unused approval is [Continuation_left_for_next_turn].
    [approval_is_spent] says whether the approval let its call through.
    [ensure_settled_continuation_chat_projection] and
    [ensure_failed_continuation_chat_projection] record the settled or the
    failed continuation of a resolution in the chat projection with that
    readiness. [keeper_name] is the Keeper whose turn took the resolution, and
    the row goes to its chat. The approval can name another one: an operator
    can give a queued row to a new owner.
    [settle_called_off] ends the decision of a chat request that was called
    off: it spends an unused approval and records the continuation as settled,
    whatever became of a call that had begun.
    [Keeper_approval_queue] includes this module. *)
open Keeper_approval_queue_result
open Keeper_approval_queue_rules

val record_resolution_delivery_failure :
  keeper_name:string -> approval_id:string -> string -> unit

val signal_resolution_after_commit :
  base_path:string -> keeper_name:string -> approval_id:string -> unit

val hitl_resolution_decision_of_approval_decision :
  Keeper_approval_queue_rules_types.decision ->
  Keeper_event_queue.hitl_resolution_decision

val deliver_resolution :
  base_path:string ->
  Keeper_approval_queue_rules_types.pending_approval ->
  Keeper_approval_queue_rules_types.decision ->
  (unit, Keeper_registry_event_queue.hitl_resolution_enqueue_error) result

val ensure_resolution_chat_projection :
  base_path:string ->
  keeper_name:string ->
  approval_id:string ->
  tool_name:string option ->
  decision:decision ->
  (unit, string) result

val ensure_replay_chat_projection :
  base_path:string ->
  keeper_name:string ->
  approval_id:string ->
  tool_name:string option ->
  outcome:resolution_replay_outcome ->
  (unit, string) result

val continuation_settled_chat_projection_present :
  base_path:string ->
  keeper_name:string ->
  approval_id:string ->
  bool

type continuation_projection_result =
  Keeper_approval_queue_result.continuation_projection_result =
  | Continuation_projection_recorded
  | Continuation_projection_not_ready
  | Continuation_projection_left_for_next_turn

val approval_is_spent :
  base_path:string -> Keeper_event_queue.hitl_resolution -> (bool, grant_error) result

val ensure_settled_continuation_chat_projection :
  base_path:string ->
  keeper_name:string ->
  keep_unused:bool ->
  resolution:Keeper_event_queue.hitl_resolution ->
  (continuation_projection_result, string) result

val ensure_failed_continuation_chat_projection :
  base_path:string ->
  keeper_name:string ->
  keep_unused:bool ->
  resolution:Keeper_event_queue.hitl_resolution ->
  route:Keeper_runtime_failure_route.route ->
  (continuation_projection_result, string) result

val settle_called_off :
  base_path:string ->
  keeper_name:string ->
  resolution:Keeper_event_queue.hitl_resolution ->
  (unit, string) result
