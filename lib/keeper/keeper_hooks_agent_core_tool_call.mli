(** What one tool call leaves behind when it ends: its line in the log, its row
    in the tool-call log, its trajectory entry, and the word to whoever waits
    for the result. *)

type on_result_ready =
  tool_call_id:string ->
  turn:int ->
  planned_index:int ->
  execution_id:Ids.Execution_id.t ->
  is_error:bool option ->
  unit

type on_executed =
  tool_name:string ->
  input:Yojson.Safe.t ->
  output_text:string ->
  progress_io_fingerprints:Keeper_tool_progress_identity.io_fingerprints option ->
  execution_evidence:Yojson.Safe.t option ->
  observation:Tool_observation.t option ->
  disposition:Tool_measurement.disposition ->
  duration_ms:float ->
  provider:string ->
  typed_outcome:Keeper_tool_outcome.t option ->
  unit

type t =
  { config : Workspace.config
  ; meta_ref : Keeper_meta_contract.keeper_meta ref
  ; turn_ctx_cell : Keeper_tool_call_log.turn_ctx_cell
  ; trace_id : string
  ; keeper_turn_id : int
  ; trajectory : Trajectory.accumulator option
  ; attribute_input :
      (tool_name:string -> Yojson.Safe.t -> Agent_observation.attribution) option
  ; row_required : unit -> bool
      (** Whether a row that did not reach the file fails the call. It fails
          anyway when only the row would have kept an attribution or a stored
          artifact. *)
  ; on_result_ready : on_result_ready option
      (** Told once the row of a call with a result is in the file. *)
  ; on_executed : on_executed
  }
(** What the tool calls of one Keeper turn have in common. *)

val answered :
  t ->
  invocation:Agent_core.Tool_contract.Invocation.t ->
  tool_name:string ->
  input:Yojson.Safe.t ->
  output:Agent_core.Types.tool_result ->
  duration_ms:float ->
  unit
(** The tool ran and gave a result, a failure included. *)

val refused :
  t ->
  invocation:Agent_core.Tool_contract.Invocation.t ->
  tool_name:string ->
  input:Yojson.Safe.t ->
  error:string ->
  duration_ms:float ->
  unit
(** Agent Core refused the arguments, so no handler ran. *)

val cancelled :
  t ->
  invocation:Agent_core.Tool_contract.Invocation.t ->
  tool_name:string ->
  input:Yojson.Safe.t ->
  error:string ->
  duration_ms:float ->
  unit
(** The call was cancelled while its handler ran. *)

module For_testing : sig
  val tool_input_shape_for_log : Yojson.Safe.t -> string
  val tool_input_keys_for_log : Yojson.Safe.t -> string
end
