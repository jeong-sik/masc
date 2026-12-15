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

type standing = Deliverable | Retired_duplicate | Uncertain of string

val pending_checker :
  state:Keeper_event_queue_state.t ->
  receipt:(occurrence_id:string ->
    (Keeper_event_queue_state.projected_disposition_witness option, string) result) ->
  Keeper_event_queue.stimulus -> int64 -> standing
(** Use under one owner lock. The resulting function checks a source and
    admission revision against the queue and its archive. A schedule needs
    a unique current pending generation. Other sources pass through. *)
