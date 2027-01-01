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
  ; trajectory : Trajectory.accumulator
  ; causal_origin : Causal_origin.t option
  ; mutable written : bool
  }

(* The turn's calls in the order they were made. *)
let execution_ids t =
  List.rev t.trajectory.entries
  |> List.filter_map (fun (entry : Trajectory.tool_call_entry) ->
    Option.map Ids.Execution_id.of_string entry.execution_id)

let create ~config ~keeper_name ~turn_kind ~trace_id ~absolute_turn
    ~requested_runtime_id ~turn_budget ~temperature ~turn_ctx_cell ~trajectory
    ~requests ~raw_trace ~causal_origin =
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
  ; trajectory
  ; causal_origin
  ; written = false
  }

let sampling t ~runtime_profile ~(wire : Turn_record.request_wire_observation option)
    : Turn_record.sampling =
  let turn_context =
    Keeper_tool_call_log_context.get_turn_context_record ~cell:t.turn_ctx_cell ()
  in
  (* A candidate can be refused before a request is built. The wire names
     the active model, even across a retry within one Agent Core attempt.
     On a cut or error the record may still name the requested runtime. *)
  let temperature, top_p =
    match Requests.checkpoint_owner t.requests, wire with
    | Some Runtime_execution.Masc_agent_core, Some request
      when String.equal runtime_profile request.runtime_profile ->
      let value =
        Runtime_inference.resolve_temperature ~runtime_id:runtime_profile
          ~fallback:(fun () -> t.temperature)
      in
      Some value, Runtime.top_p_of_runtime_id runtime_profile
    | (None | Some Official_client | Some Masc_agent_core), _ -> None, None
  in
  { temperature
  ; top_p
  ; max_tokens = None
  ; enable_thinking = turn_context.thinking_enabled
  }

(* What any turn has seen, however it ends. All that only a finished turn knows
   is absent here. *)
let seen t ~runtime_profile ~reported_run : Turn_record.t =
  let request_wire_observation = Requests.wire_observation t.requests in
  let price_input_per_million, price_output_per_million =
    Runtime.pricing_of_runtime_id runtime_profile
  in
  { execution_ids = execution_ids t
  ; keeper = t.keeper_name
  ; agent_name = t.keeper_name
  ; turn_kind = t.turn_kind
  ; trace_id = t.trace_id
  ; absolute_turn = t.absolute_turn
  ; turn_ref = Ids.Turn_ref.make ~trace_id:t.trace_id ~absolute_turn:t.absolute_turn
  ; prompt_link = Requests.prompt_link t.requests ~runtime_profile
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
  ; request_wire_observation
  ; model_input_window = Requests.model_input_window t.requests
  ; response_observed_model_input = Requests.answered_start t.requests
  ; refused_model_input = Requests.refused_start t.requests
  ; raw_trace_run_ref =
      Keeper_turn_raw_trace.recorded_run t.raw_trace ~reported:reported_run
  ; request_observations = Requests.journal t.requests
  ; sampling = sampling t ~runtime_profile ~wire:request_wire_observation
  ; usage = Turn_record.usage_unavailable
  ; turn_output_tokens = None
  ; causal_origin = t.causal_origin
  ; ts = Time_compat.now ()
  }

(* {1 What a result measured} *)

let with_measures t (result : Keeper_agent_result.run_result) (record : Turn_record.t)
  : Turn_record.t
  =
  let usage, turn_output_tokens = Keeper_agent_result.recorded_usage result in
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
  ; usage
  ; turn_output_tokens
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
  let runtime_profile, reported_run, selected_model, stop_reason =
    match result with
    | Ok (result : Keeper_agent_result.run_result) ->
      ( result.runtime_id, result.trace_ref
      , Option.bind result.runtime_observation (fun observation -> observation.selected_model)
      , Some result.stop_reason )
    | Error _ ->
      ( t.requested_runtime_id, None
      , Option.bind answer (fun (a : Keeper_run_facts.answer) -> a.selected_model)
      , Option.map (fun (a : Keeper_run_facts.answer) -> a.stop_reason) answer )
  in
  let returned : Turn_record.t =
    { (seen t ~runtime_profile ~reported_run) with
      selected_model
    ; finish_reason = Option.map Keeper_execution_receipt.stop_reason_to_string stop_reason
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
