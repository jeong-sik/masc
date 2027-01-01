(** The vendor session currently open on an ACP child. Its catalog and the
    occupancy used to detect compaction belong to that session. *)

type t
type slot
type baseline
type compaction_reading

val create : unit -> slot
val current : slot -> t option
val close_current : slot -> close:(string -> unit) -> unit
(** Detach the open session before closing it. Keep its ID and immutable
    occupancy baseline for a later resume on this child. *)

val start :
  slot -> close:(string -> unit) ->
  open_session:(unit -> (Runtime_acp_protocol.session_info, 'e) result) -> (t, 'e) result
(** A successful new session starts with an empty baseline. If opening fails,
    the previous session stays detached. Slot operations are serialized by
    the owning child's turn mutex. *)

val resume : slot -> Runtime_acp_protocol.session_info -> t
(** Attach the vendor session after a successful resume or load. A positive
    replayed count takes precedence. Without it, only a matching detached
    session supplies its last baseline, including a count lost at a Gate. *)

val info : t -> Runtime_acp_protocol.session_info
val baseline : t -> baseline
val prior_context_used : baseline -> int option

val refresh_required : t -> Runtime_acp_compaction.t -> bool
(** A replay or a late compaction can invalidate the planned delta before
    the next prompt. A newly attached session has no observed compactions. *)

val settled_projection : t -> Runtime_acp_compaction.t -> unit
(** Remember only the boundary observed when choosing the settled input.
    Changes during or after that prompt remain visible on the next one. *)

val observe_latest : t -> Runtime_acp_connection.session_context option -> unit
(** A late host count may refresh the preceding completed prompt. It cannot
    restore a count lost when a Gate stopped a prompt. *)

val reconfigure :
  Runtime_acp_connection.t -> t -> mode:string -> model:Runtime_acp_driver.model_selection ->
  ?effort:Llm_provider.Reasoning_effort.t -> unit -> (unit, Runtime_acp_error.error) result

val observe_metadata : driver:Runtime_acp_driver.driver -> t -> Runtime_acp_protocol.stream_event -> unit
val completed : t -> int option -> unit
val stopped : t -> int option -> unit

val compaction_reading :
  baseline_at_start:baseline -> Runtime_acp_client.context_compaction option -> compaction_reading

val settlement_clears_held :
  keeper_name:string -> session_id:string -> compaction_reading -> bool
