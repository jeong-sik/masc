(** The exact durable Keeper queue input for a validated schedule occurrence. *)
val keeper_name : Schedule_payload_projection.payload_view -> (string, string) result
val for_occurrence :
  request:Schedule_domain.schedule_request -> occurrence_id:string -> due_at:float -> arrived_at:float ->
  (string * Keeper_event_queue.stimulus, string) result
