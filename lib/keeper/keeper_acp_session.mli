(** The vendor session currently open on an ACP child. Its catalog and the
    occupancy used to detect compaction belong to that session. *)

type t
type slot
type baseline
type compaction_reading

val create : unit -> slot
val current : slot -> t option
val close_current : slot -> close:(string -> unit) -> unit

val start :
  slot -> close:(string -> unit) ->
  open_session:(unit -> (Runtime_acp_client.session_info, 'e) result) -> (t, 'e) result
(** Detach the previous session before closing it. A rejected start leaves the
    child without a session or an occupancy count. Slot operations are serialized
    by the owning child's turn mutex. *)

val resume : slot -> Runtime_acp_client.session_info -> t
(** A resumed session starts from its own positive replayed count, when supplied. *)

val info : t -> Runtime_acp_client.session_info
val baseline : t -> baseline
val prior_context_used : baseline -> int option

val observe_latest : t -> Runtime_acp_client.session_context option -> unit
(** A late host count may refresh the preceding completed prompt. It cannot
    restore a count lost when a Gate stopped a prompt. *)

val reconfigure :
  Runtime_acp_client.t -> t -> mode:string -> model:Runtime_acp_client.model_selection ->
  ?effort:Llm_provider.Reasoning_effort.t -> unit -> (unit, Runtime_acp_client.error) result

val observe_metadata : t -> Runtime_acp_client.stream_event -> unit
val completed : t -> int option -> unit
val stopped : t -> int option -> unit

val compaction_reading :
  baseline_at_start:baseline -> Runtime_acp_client.context_compaction option -> compaction_reading

val settlement_clears_held :
  keeper_name:string -> session_id:string -> compaction_reading -> bool
