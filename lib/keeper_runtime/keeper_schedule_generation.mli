(** Order a scheduled occurrence's admissions within one Keeper. *)
type choice = Keep | Replace | Conflict

val retain :
  state:Keeper_event_queue_state.t ->
  previous:Keeper_event_queue_state.projected_disposition_witness ->
  incoming:Keeper_event_queue_state.projected_disposition_witness -> choice
(** A terminal receipt cannot be replaced by an earlier transfer. *)

val resolve :
  state:Keeper_event_queue_state.t ->
  Keeper_event_queue_state.schedule_occurrence list ->
  Keeper_event_queue_state.projected_disposition_witness option ->
  (Keeper_event_queue_state.schedule_occurrence option, string) result
(** All observations for one post and its retired receipt, if present.
    A later generation requires an earlier transfer and a matching receiving
    binding. A duplicate from a partially completed projection keeps the
    original queue source. *)
