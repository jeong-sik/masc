
(** Tool_assignment_telemetry — Unified tool assignment lifecycle events

    Tracks the full causal chain from tool provision through execution:
    - [Assigned]: which exact tools were provided to which agent and when
    - [Called]: when a provisioned tool was actually invoked
    - [Completed]: the outcome (success/failure, duration, error classification)

    Causal linkage via [assignment_id] allows answering:
    "Agent X was given tools [A,B,C] at T0; tool B was called at T1 and
    failed at T2 with error E."

    Storage: [Dated_jsonl] at [.masc/tool-events/YYYY-MM/DD.jsonl] under the
    base path in force when an event is emitted. A server's base path never
    moves; when a test executable's does, the store is reopened under the new
    base path and the index below starts over with it.
    In-memory index: immutable atomic agent_id → latest assignment_id
    snapshot. It starts empty with the process; a call links to an assignment
    emitted since. *)

type assignment_id = string

type error_kind = Telemetry_eio.error_kind
(** Coarse tool completion error family, shared with [Telemetry_eio] so both
    telemetry surfaces spell one error-kind vocabulary. *)

val error_kind_of_string : string -> error_kind option
(** Convert a wire/log label into an internal error-kind value; [None] for a
    blank label. *)

(** Emit an [Assigned] event, update the in-memory agent→assignment index,
    and return the generated [assignment_id].

    [config_hash] defaults to a SHA256 of profile|tool_list.
    Callers that have a canonical config snapshot should pass it explicitly. *)
val emit_assigned :
  agent_id:string ->
  profile:string ->
  tool_list:string list ->
  ?config_hash:string ->
  ?reason:string ->
  unit ->
  assignment_id

(** Emit a [Called] event linked to the agent's latest assignment.
    Returns [None] when no assignment exists for the agent. *)
val emit_called :
  agent_id:string ->
  tool_name:string ->
  ?arguments_hash:string ->
  source:string ->
  unit ->
  assignment_id option

(** Emit a [Completed] event. The caller must supply the [assignment_id]
    (from [emit_called] or direct context). *)
val emit_completed :
  assignment_id:assignment_id ->
  tool_name:string ->
  success:bool ->
  duration_ms:float ->
  ?error_kind:error_kind ->
  unit ->
  unit

(** Look up the most recent [assignment_id] for an agent. *)
val find_latest_assignment_id : agent_id:string -> assignment_id option

(** Clear in-memory state (for testing). Does not touch disk. *)
val reset_for_testing : unit -> unit
