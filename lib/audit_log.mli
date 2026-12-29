(** Audit Log Writer for MASC.

    Writes immutable audit events to a date-split JSONL store under
    [<config.masc_dir>/audit/YYYY-MM/DD.jsonl] for security
    monitoring and post-incident analysis.

    A person reads the day files; the product does not. Each write is also
    published as [masc.audit_event] on the MASC event bus.

    Security basis:
      - Open Challenges in MAS Security (arxiv:2505.02077v1)
      - Immutable audit trails for post-incident analysis

    @since 0.6.0 — MASC Social v4 Tier 1 *)

type config = Workspace_utils.config

(** {1 Event types} *)

type outcome =
  | Success
  | Deferred
  | Failure of string

type gate_audit_decision =
  | Gate_deny
  | Gate_confirm
  | Gate_expired
  | Gate_unauthorized

type shared_storage_action =
  | Register
  | Probe
  | Remove
  | Grant
  | Transfer

type patch_action =
  | Save_patch
  | Delete_patch

type action =
  | ClaimTask
  | StartTask
  | DoneTask
  | CancelTask
  | ReleaseTask
  | Broadcast
  | ToolCall of string
  | GateDecision of gate_audit_decision
  | RuntimeConfigWrite
  | Shared_storage of shared_storage_action
  | Patch of patch_action
  | Custom of string

val action_to_string : action -> string
(** The [action] text of a stored row. The parametric variants ([ToolCall] /
    [GateDecision] / [Custom]) are encoded as ["<tag>:<arg>"], and
    [Shared_storage] as ["custom:shared_storage_<name>"]. [Patch] is
    ["patch_save"] or ["patch_delete"]. *)

val task_transition_action : Masc_domain.task_action -> action

(** {1 Logging — generic} *)

val log_action :
  config ->
  agent_id:string ->
  action:action ->
  ?details:Yojson.Safe.t ->
  ?trace_id:string ->
  outcome:outcome ->
  unit ->
  unit
(** Append one row stamped with the current time to today's day file, then
    publish it on the event bus. Raises when the append fails. The [log_*]
    helpers below all delegate to this. *)

(** {1 Logging — per-action helpers} *)

val log_broadcast :
  config ->
  agent_id:string ->
  message_preview:string ->
  unit -> unit
(** Truncates [message_preview] to 100 chars before logging. *)

val log_tool_call :
  config ->
  agent_id:string ->
  tool_name:string ->
  disposition:Tool_measurement.disposition ->
  error_msg:string option ->
  ?trace_id:string ->
  unit -> unit

val log_non_public_tool_call :
  config ->
  agent_id:string ->
  tool_name:string ->
  disposition:Tool_measurement.disposition ->
  error_msg:string option ->
  ?details:Yojson.Safe.t ->
  ?trace_id:string ->
  unit -> unit
(** Records under action [Custom "non_public_tool_call"] with a
    [surface=non_public] details envelope so dashboards can distinguish
    explicitly discovered MCP traffic from other registered calls. *)

val log_gate_decision :
  config ->
  agent_id:string ->
  trace_id:string ->
  decision:gate_audit_decision ->
  action_type:string ->
  confirmation_state:string ->
  unit -> unit

val write_result_to_json : (unit, string) result -> Yojson.Safe.t
(** Render the result of an audit write as a two-field JSON receipt.
    [Ok ()] becomes [{"recorded": true}]; [Error detail] becomes
    [{"recorded": false, "error": <detail>}] with the detail passed through
    {!Observability_redact.redact_text}. *)
