(** One row of the tool-call log: what it holds for a call, and the reading of
    the fields that other modules look at.

    {!Keeper_tool_call_log} appends the rows to
    [.masc/tool_calls/YYYY-MM/DD.jsonl] and finds them again. *)

val max_output_len : int
(** Bytes of a record's serialized output that reach disk; the rest is cut with
    a [...(truncated)] suffix. Exposed because payload builders order their
    fields against it — an unbounded field placed before a diagnostic one takes
    the diagnostic away with it. *)

type record_kind =
  | Tool_call
  | Lifecycle_event
      (** An opening or progress marker, not an outcome, and quality aggregators
          exclude it. A step inside an invocation, such as a vision candidate
          starting or ending, is one even when it carries the step's own
          outcome, so a reader branches on the kind before it reads an
          outcome. *)

val record_kind_of_string : string -> record_kind option

val record_kind_field : Yojson.Safe.t -> (record_kind, string) result
(** The stored record kind. A missing or null kind on a legacy row
    denotes a tool call. Unknown labels and wrong types are errors. *)

val batch_of_json : Yojson.Safe.t -> Agent_core.Tool_contract.batch_observation
(** An explicit direct call needs no scheduler id. Conflicting, malformed
    or absent evidence is unknown. *)

type call =
  { keeper_name : string
  ; tool_name : string
  ; input : Yojson.Safe.t
      (** As the tool got it. The row masks secrets and bounds each leaf. *)
  ; output_text : string
      (** What the model reads. The row keeps the first {!max_output_len}
          bytes. *)
  ; duration_ms : float
  ; wire_outcome : Tool_result.tool_call_outcome
      (** What the AGENT_CORE response said. It does not replace [disposition]:
          a completed execution has [Error] when its delivery failed afterwards.
          Readers take the execution from [disposition] and the answer from this
          one, and the row holds no third word for success.
          A caller that did not observe it passes [Unknown]. *)
  ; record_kind : record_kind
  ; model : string
      (** Only whether it is empty reaches the row, as the neutral runtime
          label. *)
  ; agent_name : string option
  ; turn_kind : Turn_record.turn_kind option
      (** Which turn made the call: a submitted operation's or the keeper's own
          cycle. Both write the same rows otherwise, so a reader that joins
          calls to a submission had to guess from timestamps (#28977). *)
  ; lane : string option
  ; tool_choice : string option
  ; thinking_enabled : bool option
  ; prompt_fingerprint : string option
  ; execution_id : Ids.Execution_id.t option
      (** The join key, shared with the trajectory row. *)
  ; tool_observation : Tool_observation.t option
      (** The producer's attribution, physical turn and progress declaration.
          Absence means the producer gave none. Readers cannot infer it. *)
  ; physical_execution_id : Ids.Execution_id.t option
      (** The exact dispatched invocation. A fresh recheck of a result has a new
          one, and repeated callbacks on one invocation share one. Absence does
          not prove a physical call. *)
  ; tool_use_id : string option
      (** The provider's id for the call, which the [agent_core:tool_called] and
          [agent_core:tool_completed] rows carry too. A blank or repeated id
          still means something beside [turn] and [planned_index], so it is
          written unchanged. *)
  ; planned_index : int option
  ; batch : Agent_core.Tool_contract.batch_observation
  ; batch_index : int option
  ; batch_size : int option
  ; execution_mode : Agent_core.Tool_contract.execution_mode option
      (** With the batch fields, the schedule Agent Core ran. Nobody has to
          infer concurrency from timing. *)
  ; typed_result : Tool_result.result option
      (** The producer's result. The row takes its disposition and names the
          artifacts in it, so that offline maintenance keeps their blobs. *)
  ; disposition :
      (unit, unit, Tool_result.tool_failure_class) Tool_result.disposition option
      (** For a caller that has the disposition and not the whole result. *)
  ; file_change_evidence : Keeper_file_change_evidence.t option
      (** Kept whole, whatever the length of [output_text]. *)
  ; file_target : Keeper_file_target.t option
      (** The file the producer resolved. A row without it names no file. *)
  ; board_action_evidence : (Board_tool_evidence.t, string) result option
      (** Read from [typed_result]'s metadata when it is [None]. *)
  ; execution_evidence : Yojson.Safe.t option
      (** Producer audit object. The small typed [command_result] becomes a
          row field of its own. Remaining diagnostics are masked and bounded
          as [input] is. *)
  ; artifact_refs : Tool_output.artifact_ref list
  ; mcp_view : Keeper_mcp_view.t option
  ; mcp_images : Tool_output.artifact_ref list
  ; made_attachments : Agent_core_sha256.t list
      (** The attachments the call stored. *)
  ; trace_id : string option
  ; session_id : string option
  ; turn : int option
  ; keeper_turn_id : int option
  ; task_id : string option
  ; sandbox_profile : string option
  ; endpoint : string option
  ; sandbox_root : string option
  ; sandbox_roots : string list option
  ; network_mode : Keeper_types_profile_sandbox.network_mode option
  ; runtime_profile : string option  (** The runtime an operator picked. *)
  ; answer_source_ids : string list
  ; result_bytes : int option
      (** The size of the output before any cut. The row says [truncated_to]
          when it kept less, which is about the row and not about what the
          Keeper got. *)
  ; input_fingerprint : string option
  ; output_fingerprint : string option
      (** The identity of the raw input and output, which the loop guard's
          cross-cycle seed reads back (task-627). The row's own [input] and
          [output] are masked and cut, so computing it from them would answer
          a different identity. The seed skips a row without them. *)
  }

val to_json : ts:float -> call -> Yojson.Safe.t
(** The row. It is a function of the call and reads no state that changes. *)

val names_what_must_last : call -> bool
(** Whether the call says something that only its row keeps: stored artifacts or
    attachments, a view, a Board write, the producer's attribution. Such a row
    is appended before the caller goes on, and a failed append is raised. *)

(** {1 Fields read back} *)

(** What a call's input was, decided on the raw input. The stored [input] is
    masked, and an oversized object becomes a preview string whose shape cannot
    be read back, so the row states this itself. *)
type input_form =
  | Arguments_input
  | Artifact_reference_input
      (** The input carried the reserved [_blob] key of
          {!Tool_output.normalized_artifact_ref_of_json}, valid or not: the
          stored form of an earlier call, not arguments. *)

val input_form_field : Yojson.Safe.t -> string * Yojson.Safe.t
(** The row field for a raw input. *)

val recorded_input_form : Yojson.Safe.t -> input_form option
(** The form a persisted row states. [None] for a row that does not carry a
    value this build writes. *)

val made_attachments_of_row : Yojson.Safe.t -> (Agent_core_sha256.t list, string) result
(** The attachments a committed row says its call stored, in order. A row
    without the field stored none. A malformed field is an error, never an
    empty list. *)

val route_evidence_json_of_tool_io :
  tool_name:string ->
  input:Yojson.Safe.t ->
  output_text:string ->
  execution_evidence:Yojson.Safe.t option ->
  Yojson.Safe.t option
(** [route_evidence_json_of_tool_io] extracts first-class route proof from a
    keeper tool call. Descriptor-backed calls always include descriptor route
    fields such as [descriptor_id], [public_name], [canonical_name], [executor],
    [backend], [sandbox], evaluation-only [eval_tags], and policy labels.
    Runtime route/status fields such as [via], [sandbox_profile],
    [network_mode], [status], and redacted command/cwd/path are added when
    present, from the output or, for a completed Execute, from its
    [execution_evidence]. *)
