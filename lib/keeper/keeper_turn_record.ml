module Requests = Keeper_turn_requests

type t =
  { config : Workspace.config
  ; keeper_name : string
  ; turn_kind : Turn_record.turn_kind
  ; trace_id : string
  ; absolute_turn : int
  ; requested_runtime_id : string
  ; turn_budget : int
  ; temperature : float
  ; turn_ctx_cell : Keeper_tool_call_log.turn_ctx_cell
  ; requests : Requests.t
  ; raw_trace : Keeper_turn_raw_trace.t
  ; execution_ids : Ids.Execution_id.t list Lazy.t
  ; mutable written : bool
  }

(* The calls of the turn itself in the order they were made, then those made
   inside another call. *)
let take_execution_ids ~trajectory accumulator =
  let called_by_the_turn =
    match trajectory with
    | None -> []
    | Some (trajectory : Trajectory.accumulator) ->
      List.rev trajectory.entries
      |> List.filter_map (fun (entry : Trajectory.tool_call_entry) ->
        Option.map Ids.Execution_id.of_string entry.execution_id)
  in
  Keeper_run_tools_hook_accumulator.take_execution_ids accumulator
    ~trajectory_execution_ids:called_by_the_turn

let create ~config ~keeper_name ~turn_kind ~trace_id ~absolute_turn
    ~requested_runtime_id ~turn_budget ~temperature ~turn_ctx_cell ~trajectory
    ~accumulator ~requests ~raw_trace =
  { config
  ; keeper_name
  ; turn_kind
  ; trace_id
  ; absolute_turn
  ; requested_runtime_id
  ; turn_budget
  ; temperature
  ; turn_ctx_cell
  ; requests
  ; raw_trace
  ; (* The accumulator hands its ids out once. A turn that is cut after {!write}
       read them still names the same calls. *)
    execution_ids = lazy (take_execution_ids ~trajectory accumulator)
  ; written = false
  }

let sampling t ~runtime_profile : Turn_record.sampling =
  let turn_context =
    Keeper_tool_call_log_context.get_turn_context_record ~cell:t.turn_ctx_cell ()
  in
  { temperature =
      Some
        (Runtime_inference.resolve_temperature ~runtime_id:runtime_profile
           ~fallback:(fun () -> t.temperature))
  ; top_p = Runtime.top_p_of_runtime_id runtime_profile
  ; max_tokens = None
  ; enable_thinking = turn_context.thinking_enabled
  }

(* What any turn has seen, however it ends. All that only a finished turn knows
   is absent here. *)
let seen t ~runtime_profile ~reported_run : Turn_record.t =
  let price_input_per_million, price_output_per_million =
    Runtime.pricing_of_runtime_id runtime_profile
  in
  { execution_ids = Lazy.force t.execution_ids
  ; keeper = t.keeper_name
  ; agent_name = t.keeper_name
  ; turn_kind = t.turn_kind
  ; trace_id = t.trace_id
  ; absolute_turn = t.absolute_turn
  ; turn_ref = Ids.Turn_ref.make ~trace_id:t.trace_id ~absolute_turn:t.absolute_turn
  ; blocks = Requests.prompt_blocks t.requests
  ; input_components = None
  ; runtime_profile
  ; selected_model = None
  ; finish_reason = None
  ; tool_surface_ref = None
  ; context_window = None
  ; provider_context_window = None
  ; price_input_per_million
  ; price_output_per_million
  ; request_latency_ms = None
  ; ttfrc_ms = None
  ; request_wire_observation = Requests.wire_observation t.requests
  ; model_input_window = Requests.model_input_window t.requests
  ; response_observed_model_input = Requests.answered_start t.requests
  ; refused_model_input = Requests.refused_start t.requests
  ; raw_trace_run_ref =
      Keeper_turn_raw_trace.recorded_run t.raw_trace ~reported:reported_run
  ; request_observations = Requests.journal t.requests
  ; sampling = sampling t ~runtime_profile
  ; usage = Turn_record.usage_unavailable
  ; turn_output_tokens = None
  ; ts = Time_compat.now ()
  }

(* {1 What a result measured} *)

let newest_request (result : Keeper_agent_result.run_result) =
  Option.bind result.runtime_observation
    (fun (observation : Runtime_observation.runtime_observation) ->
       observation.request_context)

(* Readers of a record's [usage] ask what one request carried. A runtime that
   reports its newest request apart from the turn's spend is recorded by that
   request. After a compaction Codex reports an estimate of the whole new
   history in its place: the number stays, and [input_provenance] says that no
   request of that size went out. *)
let usage (result : Keeper_agent_result.run_result) : Turn_record.usage =
  match newest_request result with
  | Some request ->
    let cached field = Option.bind request.cache field in
    { input_tokens = Some request.input_tokens
    ; output_tokens = request.output_tokens
    ; cache_creation_input_tokens =
        cached (fun cache -> cache.cache_creation_input_tokens)
    ; cache_read_input_tokens = cached (fun cache -> cache.cache_read_input_tokens)
    ; scope = Runtime_usage_scope.Per_request
    ; input_provenance = Some request.provenance
    }
  | None when result.usage_reported ->
    Turn_record.usage_of_reported_counts
      ~scope:result.usage_scope
      ~usage:result.usage
      ~telemetry:result.inference_telemetry
  | None -> Turn_record.usage_unavailable

(* Apart from {!usage} only when that is the newest request's: the reported
   spend is then the whole turn's, and its output is not that request's. *)
let turn_output_tokens (result : Keeper_agent_result.run_result) =
  match newest_request result, result.usage_scope with
  | Some _, Runtime_usage_scope.Turn_total when result.usage_reported ->
    Some result.usage.output_tokens
  | ( _
    , Runtime_usage_scope.(
        Per_request | Turn_total | Conversation_cumulative | Usage_scope_unavailable) )
    -> None

let with_measures t (result : Keeper_agent_result.run_result) (record : Turn_record.t)
  : Turn_record.t
  =
  { record with
    context_window = Some t.turn_budget
  ; provider_context_window =
      Option.bind result.runtime_observation
        (fun (observation : Runtime_observation.runtime_observation) ->
           observation.reported_context_window)
  ; request_latency_ms =
      Option.bind result.inference_telemetry (fun telemetry ->
        telemetry.request_latency_ms)
  ; ttfrc_ms =
      Option.bind result.inference_telemetry (fun telemetry -> telemetry.ttfrc_ms)
  ; usage = usage result
  ; turn_output_tokens = turn_output_tokens result
  }

(* {1 Writing it} *)

(* The span of the turn is still open on this fiber. It has no list values, so
   the blocks go as the JSON of the record and the ids are joined. *)
let put_on_span (record : Turn_record.t) =
  let blocks = `List (List.map Turn_record.prompt_block_to_json record.blocks) in
  let execution_ids = List.map Ids.Execution_id.to_string record.execution_ids in
  Otel_spans.add_attrs
    ~attrs:
      [ Otel_genai.Attr_key.masc_turn_blocks, `String (Yojson.Safe.to_string blocks)
      ; Otel_genai.Attr_key.masc_turn_profile, `String record.runtime_profile
      ; ( Otel_genai.Attr_key.masc_turn_execution_ids
        , `String (String.concat "," execution_ids) )
      ]
    ()

let write t ~result ~(answer : Keeper_run_facts.answer option) =
  let tool_surface_ref = Requests.save_tool_surface t.requests in
  let input_components = Requests.input_components t.requests in
  let runtime_profile, reported_run =
    match result with
    | Ok (result : Keeper_agent_result.run_result) -> result.runtime_id, result.trace_ref
    | Error _ -> t.requested_runtime_id, None
  in
  let returned : Turn_record.t =
    { (seen t ~runtime_profile ~reported_run) with
      selected_model =
        Option.bind answer (fun (answer : Keeper_run_facts.answer) -> answer.selected_model)
    ; finish_reason =
        Option.map
          (fun (answer : Keeper_run_facts.answer) ->
             Keeper_execution_receipt.stop_reason_to_string answer.stop_reason)
          answer
    ; tool_surface_ref
    ; input_components
    }
  in
  let record =
    match result with
    | Ok result -> with_measures t result returned
    | Error _ -> returned
  in
  Keeper_turn_record_writer.write ~config:t.config record;
  t.written <- true;
  put_on_span record

(* It names the runtime that was asked for, and no model: after a change of
   model the one that answered can be another runtime's. It has no tool list
   and no byte counts either, because a cut turn does not wait for a file and a
   pass over its input. How the turn ended is for {!Keeper_turn_log_turn} to
   say. *)
let write_cut t =
  match
    Keeper_turn_record_writer.write ~config:t.config
      (seen t ~runtime_profile:t.requested_runtime_id ~reported_run:None)
  with
  | () -> ()
  | exception exn ->
    Log.Keeper.warn ~keeper_name:t.keeper_name
      "turn record of a cut turn not written: trace=%s turn=%d err=%s"
      t.trace_id t.absolute_turn (Printexc.to_string exn)

let leave_one t work =
  match work () with
  | outcome -> outcome
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    (* A cancelled fiber cannot write a file. *)
    if not t.written then Eio.Cancel.protect (fun () -> write_cut t);
    Printexc.raise_with_backtrace exn backtrace
