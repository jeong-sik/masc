open Keeper_hooks_agent_core_types
open Keeper_hooks_agent_core_response_metrics

let sse_turn_observation = "keeper_turn_observation"

type attempt_usage =
  | Agent_core_attempt
  | Client_stream_attempt of { reported : bool }

let task_for_usage ~(meta : Keeper_meta_contract.keeper_meta) =
  Option.map Keeper_id.Task_id.to_string meta.current_task_id
;;

(* {1 Raw rows} *)

(* A raw row is the ledger's copy of a reading the turn's spend also holds.
   The commit resolves from the spend, so only an execution that ends without
   committing needs the row: the next one settles from it. [emit_cost_event]
   has logged and counted a row that did not land; there is nothing else to
   undo here. *)
let raw_row_written = function
  | Ok () -> ()
  | Error
      ( Keeper_hooks_agent_core_cost_events.Append_declined
      | Keeper_hooks_agent_core_cost_events.Append_raised _ ) -> ()
;;

(* One usage report an official client sent on its own stream while the
   turn runs ([Runtime_execution.Client_usage_stream]). The row is a raw
   observation under the scope the client reports it in, keyed by the
   official turn the client is running and the client's own identity for it.
   It is written when the report arrives, so a turn that later fails keeps
   what the client already reported. *)
let emit_client_usage_report
      ?operation_id
      ~masc_root
      ~task_id
      ~agent_name
      ~trace_id
      ~keeper_turn_id
      ?runtime_attempt
      (report : Keeper_client_usage_report.t)
  =
  (* A replaced count counts nothing. Its row says so, with no cache count,
     and keeps the vendor total that took the count's place. A cache count
     the client did not report stays unreported in the row; spend counts it
     as none. *)
  let usage =
    match report.count with
    | Keeper_client_usage_report.Running_count counts -> Some counts
    | Keeper_client_usage_report.Count_replaced -> None
  in
  raw_row_written
  @@ Keeper_hooks_agent_core_cost_events.emit_cost_event
       ?operation_id
       ~masc_root
       ~agent_name
       ~task_id
       ~trace_id
       ~keeper_turn_id
       ~agent_core_turn_ordinal:report.official_turn
       ~model:report.model
       ~usage_projection:(Cost_ledger.Raw_observation report.usage_scope)
       ~response_id:report.response_id
       ~conversation:(report.conversation_id, report.position)
       ~spend_observation:(Keeper_spend_observation.Client_report report)
       ?vendor_total_tokens:report.vendor_total_tokens
       ?runtime_attempt
       ~usage:(Sample usage)
       ()
;;

(* {1 What a response says} *)

(* Exhaustive over [content_block] on purpose: a new text-bearing variant has
   to be decided here and not dropped in silence. *)
let visible_text content =
  content
  |> List.filter_map (fun (block : Llm_provider.Types.content_block) ->
    match block with
    | Llm_provider.Types.Text text -> Some text
    | Llm_provider.Types.Thinking _
    | Llm_provider.Types.ReasoningDetails _
    | Llm_provider.Types.RedactedThinking _
    | Llm_provider.Types.ToolUse _
    | Llm_provider.Types.ToolReference _
    | Llm_provider.Types.ToolResult _
    | Llm_provider.Types.Image _
    | Llm_provider.Types.Document _
    | Llm_provider.Types.Audio _ -> None)
  |> String.concat "\n"
;;

(* The complete pair is the only observation that the resolver can
   settle. The raw ledger additionally keeps individual reported fields. *)
let usage_of_response (response : Agent_core.Types.api_response) report
  : Keeper_hooks_agent_core_cost_events.reading =
  match report with
  | Some (u : Agent_core.Types.api_usage) ->
    Sample
      (Some
         { input_tokens = u.input_tokens
         ; output_tokens = u.output_tokens
         ; cache_creation_input_tokens = Agent_core.Types.reported_cache_creation_input_tokens response
         ; cache_read_input_tokens = Agent_core.Types.reported_cache_read_input_tokens response
         ; cost_usd = u.cost_usd
         })
  | None ->
    let counts = Agent_core.Types.reported_tokens response in
    let price =
      match charge (Option.bind response.usage (fun u -> u.cost_usd)) with
      | Valid_charge amount -> Some amount
      | Missing_charge | Invalid_charge -> None
    in
    (match counts.reported_input_tokens, counts.reported_output_tokens, price with
     | None, None, None -> Sample None
     | input, output, price -> Partial { input; output; price })
;;

let sample_of_usage = function
  | Keeper_hooks_agent_core_cost_events.Sample pair -> pair
  | Partial _ -> None
;;

(* Anthropic and Gemini fill [request_latency_ms] and leave [timings] empty, so
   each is read by itself. *)
let timings (response : Agent_core.Types.api_response) =
  Option.bind response.telemetry (fun (telemetry : Agent_core.Types.inference_telemetry) ->
    telemetry.timings)
;;

let timing response (field : Agent_core.Types.inference_timings -> _ option) =
  Option.bind (timings response) field
;;

(* {1 What it leaves behind} *)

type t =
  { meta_ref : Keeper_meta_contract.keeper_meta ref
  ; operation_id : Keeper_operation_id.t option
  ; trace_id : string
  ; keeper_turn_id : int
  ; trajectory : Trajectory.accumulator option
  ; current_runtime_attempt : unit -> (string * string * int) option
  ; current_attempt_usage : unit -> attempt_usage option
  ; reserve_response_capture :
      runtime_attempt:(string * string * int) option -> turn:int -> Keeper_reply_capture.id option
  ; on_usage :
      task_id:string option ->
      response_id:string ->
      ordinal:int ->
      model:string ->
      Keeper_usage_resolution.sample option ->
      unit
  }

(* An Agent Core response is one provider request, and the turn's spend reads
   it here. An official client's response repeats what its stream already
   reported, and that report is its reading. The raw row keeps the same
   observation, so a later reader can observe it again exactly. *)
let observe_spend t ~attempt ~task_id ~turn ~model ~usage response_id =
  match attempt with
  | Some Agent_core_attempt ->
    let usage = sample_of_usage usage in
    t.on_usage ~task_id ~response_id ~ordinal:turn ~model usage;
    Some
      (Keeper_spend_observation.Agent_core_response
         { response_id; ordinal = turn; model; usage })
  | Some (Client_stream_attempt _) | None -> None
;;

let log_untrusted_usage ~keeper_name ~usage ~usage_trust telemetry =
  match usage_trust, sample_of_usage usage with
  | Keeper_usage_trust.Usage_untrusted reasons, Some usage ->
    let level, finding =
      if Keeper_usage_trust.warns_operator usage_trust
      then Log.Warn, "untrusted"
      else Log.Info, "unavailable"
    in
    let context_max =
      Option.fold ~none:"-" ~some:string_of_int (context_max_of_telemetry telemetry)
    in
    Log.Keeper.emit
      level
      ~keeper_name
      (Printf.sprintf
         "after_turn usage telemetry %s runtime_lane=%s reasons=%s input=%d output=%d \
          context_max=%s"
         finding
         runtime_lane_label
         (String.concat "," reasons)
         usage.input_tokens
         usage.output_tokens
         context_max)
  | Keeper_usage_trust.Usage_missing, _
  | Keeper_usage_trust.Usage_trusted, _
  | Keeper_usage_trust.Usage_untrusted _, None -> ()
;;

(* Only the transport observes the request mode, and timing is no substitute
   for that evidence. Cache counts have their own owner in the usage
   resolution, after scope and resume are known. *)
let record_metrics ~keeper_name ~model (response : Agent_core.Types.api_response) =
  let telemetry = response.telemetry in
  let provider =
    match telemetry with
    | Some { provider_kind = Some kind; _ } ->
      Llm_provider.Provider_config.string_of_provider_kind kind
    | Some { provider_kind = None; _ } | None -> runtime_lane_label
  in
  let reasoning_output_tokens =
    Option.bind telemetry (fun (telemetry : Agent_core.Types.inference_telemetry) ->
      telemetry.reasoning_tokens)
  in
  (match reasoning_output_tokens with
   | Some tokens when tokens > 0 ->
     Otel_metric_store.inc_counter
       Otel_metric_store.metric_llm_provider_reasoning_tokens
       ~labels:[ "provider", provider; "model", model ]
       ~delta:(Float.of_int tokens)
       ()
   | Some _ | None -> ());
  Llm_metric_bridge.emit_keeper_turn_details
    ?reasoning_output_tokens
    ~finish_reason:(stop_reason_to_label response.stop_reason)
    ();
  record_llm_inference_latency_metric ~telemetry;
  record_response_content_quality_metric ~keeper_name response;
  record_llm_tok_s_metrics ~telemetry
;;

(* [tokens] alone is a numerator. Runtimes in one fleet declare windows from
   200K to 1M, so the same absolute count means a different amount of pressure
   per keeper. The window on the line lets the log be compared across them. An
   absent window is left out: a zero read as a window of zero (25 lines in the
   two hours to 2026-08-22T02:03Z). Which fields the line carries is decided in
   [turn_log_line], where a test can see it. *)
let log_turn
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~turn
      ~model
      ~usage
      (response : Agent_core.Types.api_response)
  =
  let telemetry = response.telemetry in
  Log.Keeper.info
    ~keeper_name:meta.name
    "%s"
    (turn_log_line
       ({ turn
        ; total_turns = meta.runtime.usage.total_turns
        ; runtime_lane = model
        ; tokens =
            (match sample_of_usage usage with
             | Some { input_tokens; output_tokens; _ }
               when input_tokens >= 0 && output_tokens >= 0 && input_tokens <= max_int - output_tokens ->
               Some (input_tokens + output_tokens)
             | None | Some _ -> None)
        ; context_window = context_max_of_telemetry telemetry
        ; wall_tok_s =
            Option.bind (Agent_core.Types.reported_tokens response).reported_output_tokens
              (fun output_tokens ->
                 wall_tokens_per_second ~usage_missing:false ~output_tokens ~telemetry)
        ; prompt_tok_s = timing response (fun timings -> timings.prompt_per_second)
        ; decode_tok_s = timing response (fun timings -> timings.predicted_per_second)
        ; cache_n = timing response (fun timings -> timings.cache_n)
        ; prompt_n = timing response (fun timings -> timings.prompt_n)
        ; latency_ms =
            Option.bind telemetry (fun (telemetry : Agent_core.Types.inference_telemetry) ->
              telemetry.request_latency_ms)
        ; thinking = summarize_thinking_blocks response.content
        }
        : turn_log_fields))
;;

(* The scope of the response's raw row, or [None] when it gets no row.

   An official client reports usage on its own stream through
   [emit_client_usage_report]: a response that carries usage after such a
   report only repeats it. A response without usage (a host stop, which ends
   the turn before the client reports on the response that asked for it; a
   result without usage) gets a row that records the missing usage under no
   scope, whether or not earlier reports of the attempt arrived. A count this
   hook cannot place (no dispatched attempt; a client response no report
   preceded) is written under no scope rather than a guessed one. *)
let raw_row_scope ~usage =
  let usage_missing =
    match usage with
    | Keeper_hooks_agent_core_cost_events.Sample None -> true
    | Sample (Some _) | Partial _ -> false
  in
  function
  | Some (Client_stream_attempt { reported = true }) when not usage_missing -> None
  | Some (Client_stream_attempt _) | None -> Some Runtime_usage_scope.Usage_scope_unavailable
  | Some Agent_core_attempt ->
    Some
      (if usage_missing
       then Runtime_usage_scope.Usage_scope_unavailable
       else Runtime_usage_scope.Per_request)
;;

let write_raw_row
      t
      ~masc_root
      ~agent_name
      ~task_id
      ~turn
      ~model
      ~usage
      ~spend_observation
      ~runtime_attempt
      ~request_capture_id
      (response : Agent_core.Types.api_response)
      scope
  =
  raw_row_written
  @@ Keeper_hooks_agent_core_cost_events.emit_cost_event
       ?operation_id:t.operation_id
       ~masc_root
       ~agent_name
       ~task_id
       ~trace_id:t.trace_id
       ~keeper_turn_id:t.keeper_turn_id
       ~agent_core_turn_ordinal:turn
       ~model
       ~usage_projection:(Cost_ledger.Raw_observation scope)
       ~response_id:response.id
       ?spend_observation
       ?runtime_attempt
       ?request_capture_id
       ~usage
       ?telemetry:response.telemetry
       ()
;;

(* The live event of this one request. [cache_read_tokens] is what the
   provider's usage says, and [cache_n] / [prompt_n] are wire timings
   (llama-server, Ollama) of prompt tokens reused and freshly read. They mean
   different things and are never merged. The turn's sum rides
   [keeper_turn_complete]. *)
let announce
      t
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~turn
      ~tool_calls_made
      ~usage
      (response : Agent_core.Types.api_response)
  =
  let counts = Agent_core.Types.reported_tokens response in
  let price, cache_read =
    match usage with
    | Keeper_hooks_agent_core_cost_events.Sample (Some sample) ->
      sample.cost_usd, sample.cache_read_input_tokens
    | Partial reading -> reading.price, Agent_core.Types.reported_cache_read_input_tokens response
    | Sample None -> None, None
  in
  Sse_announcement.send ~event:sse_turn_observation ~keeper_name:meta.name (fun () ->
    Keeper_event_topic.of_keeper_name meta.name
    |> Option.iter (fun about ->
      Sse.broadcast
        ~about
        (`Assoc
            [ key_type, `String sse_turn_observation
            ; "usage_projection", `String "raw_observation"
            ; "response_id", Json_encode.string_opt (String_util.trim_nonempty response.id)
            ; key_name, `String meta.name
            ; key_turn, `Int turn
            ; key_model_used, `Null
            ; key_input_tokens, Json_encode.int_opt counts.reported_input_tokens
            ; key_output_tokens, Json_encode.int_opt counts.reported_output_tokens
            ; key_cost_usd, Json_encode.float_opt price
            ; key_tool_calls_made, `Int tool_calls_made
            ; key_cache_read_tokens, Json_encode.int_opt cache_read
            ; ( key_cache_n
              , Json_encode.int_opt (timing response (fun timings -> timings.cache_n)) )
            ; ( key_prompt_n
              , Json_encode.int_opt (timing response (fun timings -> timings.prompt_n)) )
            ; key_total_turns, `Int meta.runtime.usage.total_turns
            ; key_keeper_turn_id, `Int t.keeper_turn_id
            ; key_ts_unix, `Float (Unix.gettimeofday ())
            ])))
;;

let record t ~turn ~tool_calls_made (response : Agent_core.Types.api_response) =
  let meta = !(t.meta_ref) in
  let keeper_name = meta.name in
  let task_id = task_for_usage ~meta in
  let model = resolve_after_turn_model ~keeper_name ~response in
  let report = Keeper_usage_trust.reported_usage response in
  let usage_trust = Keeper_usage_trust.of_usage report in
  record_usage_anomaly_metrics ~keeper_name usage_trust;
  let usage = usage_of_response response report in
  let attempt = t.current_attempt_usage () in
  let runtime_attempt = t.current_runtime_attempt () in
  let request_capture_id =
    match attempt with
    | Some Agent_core_attempt -> t.reserve_response_capture ~runtime_attempt ~turn
    | Some (Client_stream_attempt _) | None -> None
  in
  let spend_observation =
    observe_spend t ~attempt ~task_id ~turn ~model ~usage response.id
  in
  log_untrusted_usage ~keeper_name ~usage ~usage_trust response.telemetry;
  record_metrics ~keeper_name ~model response;
  log_turn ~meta ~turn ~model ~usage response;
  Option.iter
    (fun (trajectory : Trajectory.accumulator) ->
       (* The transcript joins trace rows on the turn, so the tool calls that
          follow carry the number the runtime gave this response. *)
       Trajectory.set_turn trajectory turn;
       Option.iter
         (write_raw_row
            t
            ~masc_root:trajectory.masc_root
            ~agent_name:keeper_name
            ~task_id
            ~turn
            ~model
            ~usage
            ~spend_observation
            ~runtime_attempt
            ~request_capture_id
            response)
         (raw_row_scope ~usage attempt);
       (* Every response's reasoning: a capture after the run saw only the
          last one's. *)
       Keeper_agent_run_thinking_trajectory.persist_response_content
         ~keeper_name
         ~trajectory_acc:t.trajectory
         ~turn
         response.content)
    t.trajectory;
  announce t ~meta ~turn ~tool_calls_made ~usage response
;;
