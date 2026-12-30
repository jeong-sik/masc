val json_member : string -> Yojson.Safe.t -> Yojson.Safe.t

val json_int_opt_member : string -> Yojson.Safe.t -> int option

val json_float_opt_member : string -> Yojson.Safe.t -> float option

val json_string_opt_member : string -> Yojson.Safe.t -> string option

val json_bool_opt_member : string -> Yojson.Safe.t -> bool option

val goal_ids_of_json : Yojson.Safe.t -> string list

val keeper_turn_id_of_json : Yojson.Safe.t -> int option

val timeline_event_json :
  ?trace_id:string ->
  ?keeper_turn_id:int ->
  ?task_id:string ->
  ?goal_ids:string list ->
  ?next_human_action:string ->
  ?observed_at_unix:float ->
  ?observation_only:bool ->
  ts_unix:float ->
  kind:string ->
  title:string ->
  summary:string ->
  severity:string ->
  unit ->
  Yojson.Safe.t

type timeline_call
val tool_time : Yojson.Safe.t -> float option
(** The unique, representable tool timestamp used for both identity and display. *)

val timeline_call : Yojson.Safe.t -> (timeline_call, string) result
(** Retain only timeline fields and the explicit Keeper and trace identity.
    For completed Execute calls, success requires an observed zero exit
    and a confirmed reply. A background start or missing evidence leaves
    the command unsettled. A failed reply preserves the process status.
    Exclude receipt addresses, raw input and output, and private envelope
    references from the event. *)

(** The events below keep a row whose recorded time is missing, repeated or
    outside the calendar. A decision's or a receipt's time must also be after
    the epoch. Such an event is dated [observed_at_unix], is marked
    [observation_only], and says in its summary that the time was unreadable. *)

val dated : observed_at_unix:float -> summary:string -> float option -> float * bool * string
(** The time, the [observation_only] mark and the summary of an event, from the
    time its own row records. *)

val live_pending_approval_timeline_event :
  observed_at_unix:float -> Yojson.Safe.t -> Yojson.Safe.t

val approval_event_timeline_event :
  observed_at_unix:float -> Yojson.Safe.t -> Yojson.Safe.t option
(** [None] when the row names no event. *)

val decision_time : Yojson.Safe.t -> float option
val receipt_time : Yojson.Safe.t -> float option

val decision_timeline_event :
  ?next_human_action:string -> observed_at_unix:float -> Yojson.Safe.t -> Yojson.Safe.t option
(** [None] unless the row is a turn with a known outcome and a turn number. *)

val transition_timeline_event : observed_at_unix:float -> Yojson.Safe.t -> Yojson.Safe.t

val receipt_timeline_event :
  ?next_human_action:string -> observed_at_unix:float -> Yojson.Safe.t -> Yojson.Safe.t

val blocker_timeline_event :
  ?task_id:string ->
  ?goal_ids:string list ->
  ?trace_id:string ->
  ?observed_at_unix:float ->
  ts_unix:float ->
  runtime_blocker:Keeper_status_bridge_blocker.runtime_blocker_surface option ->
  next_human_action:string option ->
  ?observation_only:bool ->
  unit ->
  Yojson.Safe.t option

val tool_call_for_status : Yojson.Safe.t -> Yojson.Safe.t
(** Project a ledger row for the status tool. Apply this to the chosen
    row before exposing it, regardless of which ledger reader supplied it. *)

val latest_tool_call_json : keeper_name:string -> Yojson.Safe.t option
(** Status projection of the latest call. Private received-MCP envelope
    references remain in the audit ledger and are excluded from this view,
    which is also returned to models by the Keeper status tool. *)

val pending_approval_json_with_reader :
  read_pending:
    (base_path:string ->
    (Yojson.Safe.t list, Keeper_approval_queue_result.storage_error) result) ->
  base_path:string ->
  keeper_name:string ->
  (Yojson.Safe.t list, Keeper_approval_queue_result.storage_error) result

val sort_timeline_events :
  ?completed_turn:Yojson.Safe.t list ->
  ?tool_calls:timeline_call list ->
  Yojson.Safe.t list ->
  Yojson.Safe.t list
(** Merge the completed turn, ledger calls (oldest first) and
    other events. A dated terminal event precedes the last call it completed
    in descending order. Only explicit trace and Keeper turn numbers
    can establish this relation. Preserve every event's timestamp. *)

val latest_causal_from_timeline : Yojson.Safe.t -> Yojson.Safe.t
