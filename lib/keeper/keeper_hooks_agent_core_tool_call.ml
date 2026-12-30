open Keeper_hooks_agent_core_types
open Keeper_hooks_agent_core_response_metrics
module Invocation = Agent_core.Tool_contract.Invocation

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
  ; on_result_ready : on_result_ready option
  ; on_executed : on_executed
  }

let keeper_name t = !(t.meta_ref).name

(* {1 The line in the log} *)

let json_value_shape_for_log = function
  | `Assoc fields -> Printf.sprintf "object:%d" (List.length fields)
  | `List values -> Printf.sprintf "array:%d" (List.length values)
  | `String "" -> "string:empty"
  | `String value -> Printf.sprintf "string:%d" (String.length value)
  | `Bool _ -> "bool"
  | `Int _ | `Intlit _ -> "int"
  | `Float _ -> "number"
  | `Null -> "null"
;;

let tool_input_shape_for_log = function
  | `Assoc [] -> "object:0"
  | `Assoc fields ->
    fields
    |> List.sort (fun (left, _) (right, _) -> String.compare left right)
    |> List.map (fun (key, value) -> key ^ "=" ^ json_value_shape_for_log value)
    |> String.concat ","
  | other -> json_value_shape_for_log other
;;

let tool_input_keys_for_log = function
  | `Assoc [] -> "-"
  | `Assoc pairs -> String.concat "," (List.map fst pairs)
  | _ -> "-"
;;

let one_line_preview_for_log text =
  text
  |> String.map (function
    | '\n' | '\r' | '\t' -> ' '
    | c -> c)
  |> String_util.utf8_safe ~max_bytes:240 ~suffix:"..."
  |> String_util.to_string
;;

(* The one line a finished call leaves, so a failure takes the level of the
   class the dispatch boundary gave it. A failure that boundary did not
   classify stays an Error. *)
let line_level
      (outcome : Tool_result.tool_call_outcome)
      (disposition : (unit, unit, Tool_result.tool_failure_class) Tool_result.disposition option)
  =
  match outcome, disposition with
  | Tool_result.Error, Some (Tool_result.Failed class_) ->
    Tool_result.log_level_of_failure_class class_
  | Tool_result.Error, (Some (Tool_result.Completed () | Tool_result.Deferred ()) | None) ->
    Log.Error
  | (Tool_result.Ok | Tool_result.Unknown), _ -> Log.Info
;;

(* [params] carries key names only, which answers what the model reached for
   but not what it asked for. A repository audit could see that a gh call
   failed and not which slug it named, so "the keeper invented an org" and
   "the keeper never ran gh" read the same afterwards (#23822). A failed call
   puts the redacted argument values and the output beside it, and a
   successful one leaves both fields out.

   Both are masked by the redaction patterns, the arguments whole, so a failed
   call hands them to a worker. *)
let failure_previews ~input ~shown_output = function
  | Tool_result.Ok | Tool_result.Unknown -> None, None
  | Tool_result.Error ->
    Domain_pool_ref.submit_cpu_to_end_or_inline ~name:"tool-failure-line" (fun () ->
      ( Some
          (Observability_redact.redact_input_json input
           |> Yojson.Safe.to_string
           |> one_line_preview_for_log)
      , Some
          (shown_output
           |> Observability_redact.redact_preview ~max_len:240
           |> one_line_preview_for_log) ))
;;

let log_line t ~tool_name ~input ~shown_output ~out_len ~outcome ~disposition =
  let failed_params, error_preview = failure_previews ~input ~shown_output outcome in
  Log.Keeper.emit
    (line_level outcome disposition)
    (tool_call_log_line
       ~keeper_name:(keeper_name t)
       ({ tool = tool_name
        ; source = Keeper_tool_definition_source.resolve tool_name
        ; params = tool_input_keys_for_log input
        ; input_shape = tool_input_shape_for_log input
        ; outcome = Tool_result.string_of_tool_call_outcome outcome
        ; out_len
        ; failed_params
        ; error_preview
        }
        : tool_call_log_fields))
;;

(* {1 The row} *)

(* What every ended call can say. The turn's fields are read from the run's own
   cell and passed on: the row never falls back to a context kept somewhere
   else, which could name another run. *)
let row
      t
      ~invocation
      ~tool_name
      ~input
      ~output_text
      ~result_bytes
      ~duration_ms
      ~wire_outcome
  : Keeper_tool_call_row.call
  =
  let turn : Keeper_tool_call_log_context.turn_context =
    Keeper_tool_call_log_context.get_turn_context_record ~cell:t.turn_ctx_cell ()
  in
  let schedule = Invocation.schedule invocation in
  let batch = Invocation.batch invocation in
  let batch_index, batch_size = match batch with
    | Direct_call -> None, None
    | Batch_unknown | Scheduled_batch _ -> Some schedule.batch_index, Some schedule.batch_size in
  let execution_id = Some (Keeper_tool_invocation.execution_id invocation) in
  let keeper_name = keeper_name t in
  { keeper_name
  ; tool_name
  ; input
  ; output_text
  ; duration_ms
  ; wire_outcome
  ; record_kind = Keeper_tool_call_row.Tool_call
  ; model = current_keeper_model !(t.meta_ref)
  ; agent_name = turn.agent_name
  ; turn_kind = turn.turn_kind
  ; lane = turn.lane
  ; tool_choice = turn.tool_choice
  ; thinking_enabled = turn.thinking_enabled
  ; prompt_fingerprint = turn.prompt_fingerprint
  ; execution_id
  ; tool_observation = None
  ; physical_execution_id = execution_id
  ; tool_use_id = Some (Invocation.tool_use_id invocation)
  ; planned_index = Some schedule.planned_index
  ; batch
  ; batch_index
  ; batch_size
  ; execution_mode = Some schedule.execution_mode
  ; typed_result = None
  ; disposition = None
  ; file_change_evidence = None
  ; file_target = None
  ; board_action_evidence = None
  ; execution_evidence = None
  ; artifact_refs = []
  ; mcp_view = None
  ; mcp_images = []
  ; made_attachments = []
  ; trace_id = turn.trace_id
  ; session_id = turn.session_id
  ; turn = Some (Invocation.turn invocation)
  ; keeper_turn_id = turn.keeper_turn_id
  ; task_id = turn.task_id
  ; sandbox_profile =
      Option.map Keeper_types_profile_sandbox.sandbox_profile_to_string turn.sandbox_profile
  ; endpoint =
      Keeper_tool_call_endpoint.named_by_logged_call
        ~base_path:t.config.base_path
        ~keeper_name
        ~tool_name
        input
  ; sandbox_root = turn.sandbox_root
  ; sandbox_roots = turn.sandbox_roots
  ; network_mode = turn.network_mode
  ; runtime_profile = turn.runtime_profile
  ; answer_source_ids = turn.answer_source_ids
  ; result_bytes = Some result_bytes
  ; input_fingerprint = None
  ; output_fingerprint = None
  }
;;

(* A cancelled call has no result to announce, and the turn that would hear of
   it is being torn down. *)
let announce t ~invocation (outcome : Tool_result.tool_call_outcome) =
  let tell is_error =
    Option.iter
      (fun (notify : on_result_ready) ->
         notify
           ~tool_call_id:(Invocation.tool_use_id invocation)
           ~turn:(Invocation.turn invocation)
           ~planned_index:(Invocation.schedule invocation).planned_index
           ~execution_id:(Keeper_tool_invocation.execution_id invocation)
           ~is_error:(Some is_error))
      t.on_result_ready
  in
  match outcome with
  | Tool_result.Ok -> tell false
  | Tool_result.Error -> tell true
  | Tool_result.Unknown -> ()
;;

(* The invocation is joined to its execution first, strictly before Agent Core
   publishes ToolCompleted for the call, so the event bridge can put the same
   id on that row.

   What the handler carried cannot be made again from current state, so it is
   released only once the row holds it. The row must also be readable before
   ToolCompleted can lead to a turn record or a chat notice, autonomous plain
   tools included.

   A lost row leaves replay and debugging with a gap that looks like a turn
   that called no tool, so it is counted. [must_land] makes it fail the call. *)
let write t ~invocation ?(must_land = false) (row : Keeper_tool_call_row.call) =
  Keeper_execution_join.record
    ~invocation
    ~execution_id:
      (Ids.Execution_id.to_string (Keeper_tool_invocation.execution_id invocation));
  let in_file = ref false in
  let on_committed () =
    in_file := true;
    Keeper_tool_invocation.release invocation;
    announce t ~invocation row.wire_outcome
  in
  let withdraw () = if not !in_file then Keeper_execution_join.discard ~invocation in
  try Keeper_tool_call_log.log_row ~on_committed row with
  | Eio.Cancel.Cancelled _ as exn ->
    withdraw ();
    raise exn
  | exn ->
    withdraw ();
    record_callback_failure
      ~keeper_name:row.keeper_name
      ~callback:callback_label_post_tool_log_write;
    Log.Keeper.warn
      ~keeper_name:row.keeper_name
      "tool=%s outcome=%s row write failed: %s"
      row.tool_name
      (Tool_result.string_of_tool_call_outcome row.wire_outcome)
      (Printexc.to_string exn);
    if must_land || t.row_required () then raise exn
;;

(* {1 The trajectory} *)

let trajectory_duration_ms duration_ms =
  if (not (Float.is_finite duration_ms)) || Float.compare duration_ms 0.0 <= 0
  then 0
  else max 1 (int_of_float (Float.round duration_ms))
;;

let add_to_trajectory t (trajectory : Trajectory.accumulator) ~shown_output ~disposition
      (row : Keeper_tool_call_row.call)
  =
  let keeper_name = row.keeper_name in
  let safe_input, safe_output =
    Domain_pool_ref.submit_cpu_to_end_or_inline ~name:__FUNCTION__ (fun () ->
      ( Observability_redact.redact_input_json row.input
      , Observability_redact.redact_preview ~max_len:4000 shown_output ))
  in
  let error =
    match disposition with
    | Tool_measurement.Failed -> Some safe_output
    | Completed | Deferred -> None
  in
  let now = Time_compat.now () in
  let entry : Trajectory.tool_call_entry =
    { ts = now
    ; ts_iso = Masc_domain.iso8601_of_unix_seconds now
    ; turn = trajectory.turn
    ; tool_name = row.tool_name
    ; args = safe_input
    ; result = Some safe_output
    ; duration_ms = trajectory_duration_ms row.duration_ms
    ; error
    ; disposition = Some disposition
    ; execution_id = Option.map Ids.Execution_id.to_string row.execution_id
    }
  in
  let report_persist_error exn =
    Telemetry_coverage_gap.record
      ~masc_root:trajectory.masc_root
      ~source:"trajectory_tool_call"
      ~producer:"keeper_hooks_agent_core.post_tool_use"
      ~durable_store:
        (Trajectory.trajectory_path
           trajectory.masc_root
           trajectory.keeper_name
           trajectory.trace_id)
      ~dashboard_surface:"/api/v1/keepers/:name/tool-stats"
      ~stale_reason:"trajectory_append_failed"
      ~keeper_name
      ~trace_id:trajectory.trace_id
      ~row_ts:entry.ts ?execution_id:entry.execution_id
      ~exn
      ()
  in
  match
    Trajectory.record_entry
      ~runtime_contract:
        (Keeper_tool_call_log.runtime_observability_contract_json_for_call
           ~keeper_name
           ~cell:t.turn_ctx_cell
           ())
      ~action_radius:
        (Keeper_tool_call_log.action_radius_json_for_call
           ~cell:t.turn_ctx_cell
           ~tool_name:row.tool_name
           ~input:safe_input
           ~duration_ms:row.duration_ms
           ?error
           ?endpoint:row.endpoint
           ())
      ~on_persist_error:report_persist_error
      trajectory
      entry
  with
  | Trajectory.Recorded -> ()
  | Trajectory.Recorder_closed ->
    report_persist_error (Invalid_argument "trajectory accumulator already finalized")
;;

(* {1 How a call ends} *)

(* The producer's attribution, taken once before the row is written. The
   observer gets this same value afterwards. *)
let observe t ~tool_name ~input typed_outcome =
  Option.map
    (fun attribute ->
       { Tool_observation.attribution = attribute ~tool_name input
       ; turn_ref = Ids.Turn_ref.make ~trace_id:t.trace_id ~absolute_turn:t.keeper_turn_id
       ; declared_progress =
           Option.map
             (function
               | Keeper_tool_outcome.Progress -> Tool_observation.Progress
               | Keeper_tool_outcome.No_progress _ -> Tool_observation.No_progress
               | Keeper_tool_outcome.Error _ -> Tool_observation.Failed)
             typed_outcome
       })
    t.attribute_input
;;

let answered t ~invocation ~tool_name ~input ~(output : Agent_core.Types.tool_result) ~duration_ms =
  let keeper_name = keeper_name t in
  (* [content] is what the model reads and no authority: bytes that look like
     JSON stay opaque. The outcome the handler declared, and a completed
     Execute's audit fields (#39035), come in [_meta]. A tool that declared
     nothing stays [None]. *)
  let output_text, wire_outcome, metadata =
    match output with
    | Ok { Agent_core.Types.content; _meta; _ } -> content, Tool_result.Ok, _meta
    | Error { Agent_core.Types.message; _ } -> message, Tool_result.Error, None
  in
  let succeeded = Result.is_ok output in
  let typed_outcome = Keeper_tool_outcome_metadata.declared metadata in
  (* What the handler knew and [output] cannot say. *)
  let carried = Keeper_tool_invocation.carried invocation in
  let execution_evidence =
    match carried.execution_evidence with
    | Some _ as evidence -> evidence
    | None -> Keeper_tool_outcome_metadata.execution_evidence_of_metadata metadata
  in
  let shown_output = Keeper_mcp_view.observed_text ~recorded:output_text carried.mcp_view in
  let out_len = String.length output_text in
  log_line
    t
    ~tool_name
    ~input
    ~shown_output
    ~out_len
    ~outcome:wire_outcome
    ~disposition:carried.disposition;
  let disposition =
    match carried.disposition with
    | Some actual -> Tool_measurement.disposition actual
    | None -> if succeeded then Tool_measurement.Completed else Tool_measurement.Failed
  in
  let summary =
    tool_execution_summary
      ~tool_name
      ~model:(current_keeper_model !(t.meta_ref))
      ~disposition
      ~duration_ms
  in
  record_keeper_tool_duration_metric ~keeper_name summary;
  (* The loop guard's cross-cycle seed reads these back from the row
     (task-627). They are computed from the raw input and output, as the live
     accumulator does, so a row and a live call answer the same identity. *)
  let progress_io_fingerprints =
    Keeper_tool_progress_identity.digest_tool_io
      ~base_path:t.config.base_path
      ~tool_name
      ~input
      ~output_text
      ()
  in
  let fingerprint pick =
    Option.map
      (fun (digests : Keeper_tool_progress_identity.io_fingerprints) ->
         Agent_core_sha256.to_hex (pick digests))
      progress_io_fingerprints
  in
  let observation = observe t ~tool_name ~input typed_outcome in
  let row =
    { (row
         t
         ~invocation
         ~tool_name
         ~input
         ~output_text
           (* A tool that Agent Core runs itself never came through the handler. *)
         ~result_bytes:(Option.value carried.output_bytes ~default:out_len)
         ~duration_ms
         ~wire_outcome)
      with
      tool_observation = observation
      (* The wire outcome cannot tell a policy rejection from a runtime
         failure, and has no [Deferred]. This is the dispatch boundary's own
         word for it. *)
    ; disposition = carried.disposition
    ; file_change_evidence = carried.file_change
    ; file_target = carried.file_target
    ; board_action_evidence =
        (match carried.board_action with
         | Some _ as evidence -> evidence
         | None -> Board_tool_evidence.of_metadata metadata)
    ; execution_evidence
    ; artifact_refs = carried.artifacts @ carried.file_snapshots
    ; mcp_view = carried.mcp_view
    ; mcp_images = carried.mcp_images
    ; made_attachments = carried.made_attachments
    ; input_fingerprint = fingerprint (fun digests -> digests.input_fingerprint)
    ; output_fingerprint = fingerprint (fun digests -> digests.output_fingerprint)
    }
  in
  write
    t
    ~invocation
    ~must_land:(Option.is_some observation || not (List.is_empty carried.artifacts))
    row;
  Option.iter
    (fun trajectory -> add_to_trajectory t trajectory ~shown_output ~disposition row)
    t.trajectory;
  try
    t.on_executed
      ~tool_name
      ~input
      ~output_text:shown_output
      ~progress_io_fingerprints
      ~execution_evidence
      ~observation
      ~disposition
      ~duration_ms:summary.duration_ms
      ~provider:summary.provider
      ~typed_outcome
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    record_callback_failure ~keeper_name ~callback:callback_label_on_tool_executed;
    Log.Keeper.error
      ~keeper_name
      "on_tool_executed callback failed for %s: %s"
      tool_name
      (Printexc.to_string exn)
;;

(* Agent Core refused this call's arguments before any handler ran, so the call
   never entered [Tool_dispatch] and no dispatch observer saw it. The dashboard
   series ([Tool_metrics_persist]) is written by one of those observers, so it
   counted the call in neither its calls nor its failures. The result names the
   rejection class and says no effect began, the shape
   [handle_validation_error] gives a descriptor-level rejection, under the
   internal tool name the other observers receive. *)
let refused t ~invocation ~tool_name ~input ~error ~duration_ms =
  record_tool_use_failure ~keeper_name:(keeper_name t) ~tool_name;
  let rejection : Tool_result.result =
    Tool_result.Failed
      { effect_disposition = Tool_result.Proven_pre_effect
      ; class_ = Tool_result.Policy_rejection
      ; message = error
      ; data_source = Tool_result.Explicit_data `Null
      ; metadata = None
      ; tool_name = Keeper_tool_descriptor_resolution.canonical_tool_name tool_name
      ; duration_ms
      } in
  let logged =
    row t ~invocation ~tool_name ~input ~output_text:error
      ~result_bytes:(String.length error) ~duration_ms ~wire_outcome:Tool_result.Error in
  let logged = { logged with typed_result = Some rejection } in
  write t ~invocation logged;
  Option.iter (fun trajectory ->
    add_to_trajectory t trajectory ~shown_output:error ~disposition:Tool_measurement.Failed logged)
    t.trajectory;
  Tool_dispatch.run_dispatch_observers Dispatch_outcome.Handled (Some rejection)
;;

(* The call has no result, and its effect may or may not have happened.
   [Unknown] with no disposition reads back as [Recorded_unsettled], so the row
   is on the record without counting as a failure. A disposition the dispatch
   boundary already set means the handler finished before the cancellation
   reached the dispatcher, and the row carries it. *)
let cancelled t ~invocation ~tool_name ~input ~error ~duration_ms =
  let carried = Keeper_tool_invocation.carried invocation in
  write
    t
    ~invocation
    { (row
         t
         ~invocation
         ~tool_name
         ~input
         ~output_text:error
         ~result_bytes:(String.length error)
         ~duration_ms
         ~wire_outcome:Tool_result.Unknown)
      with
      disposition = carried.disposition
    ; board_action_evidence = carried.board_action
    }
;;

module For_testing = struct
  let tool_input_shape_for_log = tool_input_shape_for_log
  let tool_input_keys_for_log = tool_input_keys_for_log
end
