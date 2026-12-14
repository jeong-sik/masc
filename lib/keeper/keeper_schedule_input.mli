(** The exact durable Keeper queue input for a validated schedule occurrence. *)
val keeper_name : Schedule_payload_projection.payload_view -> (string, string) result
val for_occurrence :
  request:Schedule_domain.schedule_request -> occurrence_id:string -> due_at:float -> arrived_at:float ->
  (string * Keeper_event_queue.stimulus, string) result

val verify_source :
  expected:Keeper_event_queue.stimulus ->
  Keeper_event_queue_state.schedule_occurrence_source ->
  (Keeper_event_queue.stimulus, string) result
(** Reconstruct the exact stored stimulus from a schedule request. Arrival
    time and the current priority belong to the queue. A pre-occurrence-id
    row can omit its nested id only without a result destination and with
    the exact enclosing post and all remaining payload fields. The same
    comparison applies to a full source and a compact terminal witness. *)
