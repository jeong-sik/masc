(** The exact durable Keeper queue input for a validated schedule occurrence. *)
val keeper_name : Schedule_payload_projection.payload_view -> (string, string) result
val for_routed_occurrence :
  patchbay_route:Patchbay_engine.schedule_wake option ->
  request:Schedule_domain.schedule_request -> occurrence_id:string -> due_at:float -> arrived_at:float ->
  (string * Keeper_event_queue.stimulus, string) result
(** Reconstitute an admitted occurrence from its definition and the cables
    selected by Patchbay. No connector coordinates come from the patch. *)

val for_occurrence :
  request:Schedule_domain.schedule_request -> occurrence_id:string -> due_at:float -> arrived_at:float ->
  (string * Keeper_event_queue.stimulus, string) result
