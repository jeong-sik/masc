(** Bind an operation to the owner of the source queue. Both the full
    receipt and its compact projection must use the same authority. *)
val receipt : keeper_name:string -> Keeper_event_queue_state.transition_receipt -> bool
val witness : keeper_name:string -> Keeper_event_queue_state.projected_disposition_witness -> bool
val keep : keeper_name:string -> Keeper_event_queue_state.transition_receipt -> bool

val same_witness :
  Keeper_event_queue_state.projected_disposition_witness ->
  Keeper_event_queue_state.projected_disposition_witness -> bool

val matches_witness :
  Keeper_event_queue_state.projected_disposition_witness ->
  Keeper_event_queue_state.transition_receipt -> bool
