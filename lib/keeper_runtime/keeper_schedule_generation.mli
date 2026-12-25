(** Order a scheduled occurrence's admissions within one Keeper. *)
type choice = Keep | Replace | Conflict

val validate_address : Keeper_event_queue.stimulus -> (unit, string) result
(** A scheduled post needs its own occurrence ID. Only an unrouted
    schedule may omit the nested identifier. *)

val retain :
  base_path:string -> keeper_name:string -> state:Keeper_event_queue_state.t ->
  previous:Keeper_event_queue_state.projected_disposition_witness ->
  incoming:Keeper_event_queue_state.projected_disposition_witness -> (choice, string) result
(** A terminal receipt cannot be replaced by an earlier transfer. An error
    names the receiving receipt that could not be read. *)

val resolve :
  base_path:string -> keeper_name:string -> state:Keeper_event_queue_state.t ->
  Keeper_event_queue_state.schedule_occurrence list ->
  Keeper_event_queue_state.projected_disposition_witness option ->
  (Keeper_event_queue_state.schedule_occurrence option,
   string Keeper_event_queue_transition_laws.Observation.failure) result
(** All observations for one post and its retired receipt, if present.
    A later generation requires an earlier transfer and a matching receiving
    binding. A duplicate from a partially completed projection keeps the
    original queue source. [Unavailable] names a receiving binding that could
    not be read, and [Inconsistent] says which observations disagree. *)

val plan_incoming :
  base_path:string -> keeper_name:string ->
  current:Keeper_event_queue_state.t -> next:Keeper_event_queue_state.t -> inserted:bool ->
  receipt:Keeper_event_queue_state.projected_disposition_witness option ->
  Keeper_event_queue_state.accepted_transfer -> (unit -> (unit, string) result, string) result
(** Validate the proposed projection under the queue lock. Only a new
    arrival can supply a receiving stamp. Execute the resulting action
    before committing that projection, never for preflight or replay. *)

type standing = Deliverable | Retired_duplicate | Uncertain of string

val pending_checker :
  base_path:string -> keeper_name:string -> state:Keeper_event_queue_state.t ->
  receipt:(occurrence_id:string ->
    (Keeper_event_queue_state.projected_disposition_witness option, string) result) ->
  Keeper_event_queue.stimulus -> int64 -> standing
(** Use under one owner lock. The resulting function checks a source and
    admission revision against the queue and its archive. A schedule needs
    a unique current pending generation. Other sources pass through. *)
