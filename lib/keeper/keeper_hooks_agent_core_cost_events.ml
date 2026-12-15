(** Cost ledger event helpers for [Keeper_hooks_agent_core]. *)

open Keeper_hooks_agent_core_types
open Keeper_hooks_agent_core_response_metrics

let cost_emit_source_metric = Otel_metric_store.metric_cost_emit_zero_source

let () =
  Otel_metric_store.register_counter
    ~name:cost_emit_source_metric
    ~help:
      "Total cost.jsonl emits whose cost source is not a reported non-zero \
       value. Labels: \
       source ∈ {missing_usage, reported_zero, \
       agent_core_cost_unreported}. A high \
       [agent_core_cost_unreported] rate means AGENT_CORE did not annotate usage with cost; \
       [reported_zero] is a usage record that carried a cost of zero (a free \
       model, a subscription call inside its limits, or a zero catalog price); \
       [missing_usage] rate points at the provider adapter not surfacing usage. \
       See #10318 and #13698."
    ()

let classify_cost_usd_source ~usage_missing ~cost_usd =
  if usage_missing then cost_label_usage_missing
  else
    match cost_usd with
    | Some cost when Float.compare cost 0.0 <> 0 -> cost_source_computed
    | Some _ -> cost_source_reported_zero
    | None -> cost_label_agent_core_cost_unreported

let record_cost_emit_source source =
  if not (String.equal source cost_source_computed) then
    Otel_metric_store.inc_counter cost_emit_source_metric
      ~labels:[ (label_source, source) ]
      ()

let cache_miss_input_tokens ~input_tokens ~cache_creation_input_tokens
    ~cache_read_input_tokens =
  input_tokens - cache_creation_input_tokens - cache_read_input_tokens

(* The fields a request row's cache facts are written under and read back
   from by [request_cache_fields_of_json]. *)
let runtime_id_field = "runtime_id"
let request_latency_ms_field = "request_latency_ms"
let cache_creation_tokens_field = "cache_creation_tokens"
let cache_read_tokens_field = "cache_read_tokens"
let cache_write_lifetime_field = "cache_write_lifetime"

(* What the gateway said one request spent, as the three ledger keys carry it.
   The label is the gateway's own, written as it arrived. *)
let gateway_spend_fields_value (spend : Agent_core.Types.reported_gateway_spend)
  : Gateway_spend_fields.t =
  { Gateway_spend_fields.billing_source =
      Option.map
        Agent_core.Types.Gateway_billing_source.to_string
        spend.Agent_core.Types.billing_source
  ; list_cost_usd = spend.Agent_core.Types.list_cost_usd
  ; allowance_usd = spend.Agent_core.Types.allowance_usd
  }
;;

(** Append a cost event to the dated cost ledger for per-task cost attribution.
    Schema matches bin/masc_cost.ml with an additional "source" field to
    distinguish automatic entries from manual CLI entries.  #10318 adds
    a [cost_usd_source] field so each row is self-describing about
    why [cost_usd] is what it is.

    Called from [after_turn] hook when a trajectory accumulator is present. *)
type assembled_cost_event_payload = {
  payload : Yojson.Safe.t;
  provider : string;
  cost_status_label : string;
  cost_status_reason_label : string;
  cost_usd_source : string;
}

let assemble_cost_event_payload
    ~(agent_name : string)
    ~(task_id : string option)
    ~(trace_id : string)
    ~(keeper_turn_id : int)
    ~(agent_core_turn_ordinal : int)
    ~(model : string)
    ~(input_tokens : int)
    ~(output_tokens : int)
    ~(cost_usd : float option)
    ~(usage_projection : Cost_ledger.usage_projection)
    ?operation_id
    ?response_id
    ?runtime_attempt
    ?conversation
    ?spend_observation
    ?vendor_total_tokens
    ?resolution_status
    ?(cache_creation_input_tokens : int option)
    ?(cache_read_input_tokens : int option)
    ?(usage_missing : bool = false)
    ?usage_trust
    ?(telemetry : Agent_core.Types.inference_telemetry option)
    () : assembled_cost_event_payload =
  let int_field name = function
    | Some n -> [ (name, `Int n) ]
    | None -> []
  in
  let float_field name = function
    | Some v -> [ (name, `Float v) ]
    | None -> []
  in
  let reported_cache_creation, reported_cache_read =
    if usage_missing then None, None
    else
      match telemetry, usage_projection with
      | Some { reported_cache_usage = Some reported; _ }, Cost_ledger.Raw_observation _ ->
          reported.cache_creation_input_tokens, reported.cache_read_input_tokens
      | Some { reported_cache_usage = Some reported; _ },
        (Cost_ledger.Resolved_delta | Cost_ledger.Resolved_attempt_delta _) ->
          let resolved_creation =
            match reported.cache_creation_input_tokens with
            | Some _ -> cache_creation_input_tokens
            | None -> None
          in
          let resolved_read =
            match reported.cache_read_input_tokens with
            | Some _ -> cache_read_input_tokens
            | None -> None
          in
          resolved_creation, resolved_read
      | (Some { reported_cache_usage = None; _ } | None), _ ->
          cache_creation_input_tokens, cache_read_input_tokens
  in
  let usage_for_trust : Agent_core.Types.api_usage =
    {
      input_tokens;
      output_tokens;
      cache_creation_input_tokens = Option.value reported_cache_creation ~default:0;
      cache_read_input_tokens = Option.value reported_cache_read ~default:0;
      cost_usd;
    }
  in
  let usage_trust =
    match usage_trust with
    | Some usage_trust -> usage_trust
    | None ->
        classify_usage_trust
          ?usage:(if usage_missing then None else Some usage_for_trust)
          ()
  in
  let provider = runtime_lane_label in
  (* Cost and token validity are independent observations. *)
  let cost_status = cost_status_for_event ~usage_missing ~usage:usage_for_trust in
  (* #18460: when the response model is a runtime selector alias (e.g. "auto"),
     prefer the canonical model id from telemetry so downstream cost analysis
     can look up the actual model instead of the unresolved alias. *)
  let key_model_value =
    match canonical_model_id_of_telemetry telemetry with
    | Some canonical_id -> canonical_id
    | None -> model
  in
  let cost_status_label = cost_status_to_string cost_status in
  let cost_status_reason_label = cost_status_reason cost_status in
  let cache_token_fields =
    [
      ( cache_creation_tokens_field,
        match reported_cache_creation with
        | Some n -> `Int n
        | None -> `Null );
      ( cache_read_tokens_field,
        match reported_cache_read with
        | Some n -> `Int n
        | None -> `Null );
      ( "cache_miss_input_tokens",
        match reported_cache_read with
        | None -> `Null
        | Some read ->
            let creation = Option.value reported_cache_creation ~default:0 in
            `Int
              (cache_miss_input_tokens
                 ~input_tokens
                 ~cache_creation_input_tokens:creation
                 ~cache_read_input_tokens:read) );
    ]
  in
  (* Input includes cache creation after provider normalization. Cache misses
     alone exclude those writes, so they are not the non-cached input total.
     An invalid partition is unknown, never a clamped zero observation. *)
  let non_cached_input_tokens =
    match reported_cache_read with
    | None -> `Null
    | Some read ->
        let creation = Option.value reported_cache_creation ~default:0 in
        if usage_missing || input_tokens < 0 || read < 0 || creation < 0
           || read > input_tokens
           || creation > input_tokens - read
        then `Null
        else `Int (input_tokens - read)
  in
  (* A raw observation and an attempt's resolved reading both belong to one
     attempt, one client response and one conversation, and name them. The
     turn's resolved spend is the turn's, and names none. *)
  let attempt_fields =
    match usage_projection, runtime_attempt with
    | (Cost_ledger.Raw_observation _ | Cost_ledger.Resolved_attempt_delta _),
      Some (run_id, runtime_id, index) ->
        [ "routing_run_id", `String run_id
        ; runtime_id_field, `String runtime_id
        ; "lane_attempt_index", `Int index ]
    | (Cost_ledger.Raw_observation _ | Cost_ledger.Resolved_attempt_delta _), None
    | Cost_ledger.Resolved_delta, _ ->
        [ "routing_run_id", `Null; runtime_id_field, `Null; "lane_attempt_index", `Null ]
  in
  let response_id =
    match usage_projection, response_id with
    | (Cost_ledger.Raw_observation _ | Cost_ledger.Resolved_attempt_delta _), Some id ->
        (match String_util.trim_nonempty id with
         | Some id -> `String id
         | None -> `Null)
    | (Cost_ledger.Raw_observation _ | Cost_ledger.Resolved_attempt_delta _), None
    | Cost_ledger.Resolved_delta, _ -> `Null
  in
  (* The lifetime the request asked its cache writes to keep. Like the response
     id it is one request's fact: the turn's resolved spend may sum requests
     that asked differently, and names none. *)
  let cache_write_lifetime =
    match usage_projection, telemetry with
    | (Cost_ledger.Raw_observation _ | Cost_ledger.Resolved_attempt_delta _),
      Some { cache_write_lifetime = Some lifetime; _ } ->
        `String (Agent_core.Types.cache_write_lifetime_to_string lifetime)
    | (Cost_ledger.Raw_observation _ | Cost_ledger.Resolved_attempt_delta _),
      (Some { cache_write_lifetime = None; _ } | None)
    | Cost_ledger.Resolved_delta, _ -> `Null
  in
  (* The client conversation the counts belong to. A raw observation also
     keeps the client's own total, which a conversation-cumulative count is
     read against; a resolved reading is already a delta and needs neither
     that total nor the turn's settlement. *)
  let conversation_fields =
    match usage_projection, conversation with
    | (Cost_ledger.Raw_observation _ | Cost_ledger.Resolved_attempt_delta _),
      Some (conversation_id, position) ->
        [ "conversation_id", `String conversation_id
        ; "conversation_position",
          `String (Keeper_usage_resolution.position_to_string position) ]
    | (Cost_ledger.Raw_observation _ | Cost_ledger.Resolved_attempt_delta _), None
    | Cost_ledger.Resolved_delta, _ ->
        [ "conversation_id", `Null; "conversation_position", `Null ]
  in
  (* How a resolved row's delta came out: a reading can end in
     [baseline_missing] or [counter_regressed] with no delta, and the row
     keeps why. *)
  let resolution_status_fields =
    match resolution_status with
    | Some status ->
      [ "resolution_status", `String (Keeper_usage_resolution.status_to_string status) ]
    | None -> []
  in
  let operation_fields =
    match usage_projection, operation_id with
    | Cost_ledger.Raw_observation _, Some id ->
      [ "operation_id", `String (Keeper_operation_id.to_string id) ]
    | Cost_ledger.Raw_observation _, None
    | (Cost_ledger.Resolved_delta | Cost_ledger.Resolved_attempt_delta _), _ -> []
  in
  (* What the turn's spend observed when it read this count. Only a raw row
     records one: a resolved row is already the spend. *)
  let spend_observation_fields =
    match usage_projection, spend_observation with
    | Cost_ledger.Raw_observation _, Some observation ->
      [ Keeper_spend_observation.field, Keeper_spend_observation.to_json observation ]
    | Cost_ledger.Raw_observation _, None
    | (Cost_ledger.Resolved_delta | Cost_ledger.Resolved_attempt_delta _), _ ->
      [ Keeper_spend_observation.field, `Null ]
  in
  let vendor_total_fields =
    match usage_projection, vendor_total_tokens with
    | Cost_ledger.Raw_observation _, Some total -> [ "vendor_total_tokens", `Int total ]
    | Cost_ledger.Raw_observation _, None
    | (Cost_ledger.Resolved_delta | Cost_ledger.Resolved_attempt_delta _), _ ->
        [ "vendor_total_tokens", `Null ]
  in
  let upstream_provider_fields =
    match usage_projection, telemetry with
    | (Cost_ledger.Raw_observation _ | Cost_ledger.Resolved_attempt_delta _),
      Some { upstream_provider = Some provider; _ } ->
      (match String_util.trim_nonempty provider with
       | Some provider -> [ "upstream_provider", `String provider ]
       | None -> [])
    | (Cost_ledger.Raw_observation _ | Cost_ledger.Resolved_attempt_delta _),
      (Some { upstream_provider = None; _ } | None)
    | Cost_ledger.Resolved_delta, _ -> []
  in
  (* The spend belongs to one request, so only the row that observes one
     request carries it. A turn total or a resolved delta that repeated it
     would be summed twice by a reader that adds the per-request rows. *)
  let gateway_spend_fields =
    let spend =
      if usage_missing then None
      else
        match usage_projection, telemetry with
        | Cost_ledger.Raw_observation Runtime_usage_scope.Per_request,
          Some { reported_gateway_spend; _ } ->
          Option.map gateway_spend_fields_value reported_gateway_spend
        | Cost_ledger.Raw_observation Runtime_usage_scope.Per_request, None
        | Cost_ledger.Raw_observation
            ( Runtime_usage_scope.Turn_total
            | Runtime_usage_scope.Conversation_cumulative
            | Runtime_usage_scope.Usage_scope_unavailable ),
          (Some _ | None)
        | (Cost_ledger.Resolved_delta | Cost_ledger.Resolved_attempt_delta _),
          (Some _ | None) -> None
    in
    Gateway_spend_fields.to_fields spend
  in
  let telemetry_fields = match telemetry with
    | Some t ->
      int_field "reasoning_tokens" t.reasoning_tokens
      @ (match t.timings with
         | Some tm ->
           int_field "cache_n" tm.cache_n
           @ int_field "prompt_n" tm.prompt_n
           @ float_field "prompt_per_second" tm.prompt_per_second
           @ float_field "hw_decode_tokens_per_second" tm.predicted_per_second
         | None -> [])
      @ float_field "peak_memory_gb" t.peak_memory_gb
      @ int_field request_latency_ms_field
          (match t.request_latency_ms with
           | Some latency_ms when latency_ms > 0 -> Some latency_ms
           | _ -> None)
    | None -> []
  in
  let wall_tok_s_fields =
    float_field "tokens_per_second"
      (wall_tokens_per_second ~usage_missing ~output_tokens ~telemetry)
  in
  let cost_usd_source = classify_cost_usd_source ~usage_missing ~cost_usd in
  let now = Time_compat.now () in
  let usage =
    if usage_missing
    then Cost_ledger.Usage_missing
    else
      (* The ledger's number is an amount to sum, so a row whose usage had no
         cost field adds nothing. That the cost was absent, and not reported
         as zero, is [cost_usd_source] and [cost_status] on the same row. *)
      Cost_ledger.Usage_reported
        { input_tokens
        ; output_tokens
        ; cost_usd = Option.value cost_usd ~default:0.0
        }
  in
  let row : Cost_ledger.t =
    { agent = agent_name
    ; task_id
    ; model = key_model_value
    ; usage
    ; usage_projection
    ; timestamp = Masc_domain.iso8601_of_unix_seconds now
    ; ts_unix = now
    ; source =
        Cost_ledger.Auto_trajectory
          { trace_id
          ; keeper_turn_id
          ; agent_core_turn_ordinal
          }
    }
  in
  let entry =
    Cost_ledger.to_json
      ~extra_fields:
        ([ ("response_id", response_id)
         ; (cache_write_lifetime_field, cache_write_lifetime)
         ; ("non_cached_input_tokens", non_cached_input_tokens)
         ; (key_provider, `String runtime_lane_label)
         ; (key_cost_status, `String cost_status_label)
         ; (key_cost_status_reason, `String cost_status_reason_label)
         ; (key_cost_usd_source, `String cost_usd_source)
         (* Pricing-observation firewall: a usage-missing turn has no
            token or cost observation in the current row. *)
         ]
         @ operation_fields
         @ attempt_fields
         @ conversation_fields
         @ spend_observation_fields
         @ vendor_total_fields
         @ resolution_status_fields
         @ Keeper_usage_trust.json_fields usage_trust
         @ cache_token_fields
         @ wall_tok_s_fields
         @ upstream_provider_fields
         @ gateway_spend_fields
         @ telemetry_fields)
      row
  in
  {
    payload = entry;
    provider;
    cost_status_label;
    cost_status_reason_label;
    cost_usd_source;
  }

let cost_event_payload
    ~(agent_name : string)
    ~(task_id : string option)
    ~(trace_id : string)
    ~(keeper_turn_id : int)
    ~(agent_core_turn_ordinal : int)
    ~(model : string)
    ~(input_tokens : int)
    ~(output_tokens : int)
    ~(cost_usd : float option)
    ~(usage_projection : Cost_ledger.usage_projection)
    ?operation_id
    ?response_id
    ?runtime_attempt
    ?conversation
    ?spend_observation
    ?vendor_total_tokens
    ?resolution_status
    ?(cache_creation_input_tokens : int option)
    ?(cache_read_input_tokens : int option)
    ?(usage_missing : bool = false)
    ?usage_trust
    ?(telemetry : Agent_core.Types.inference_telemetry option)
    () : Yojson.Safe.t =
  (assemble_cost_event_payload
     ~agent_name
     ~task_id
     ~trace_id
     ~keeper_turn_id
     ~agent_core_turn_ordinal
     ~model
     ~input_tokens
     ~output_tokens
     ~cost_usd
     ~usage_projection
     ?operation_id
     ?response_id
     ?runtime_attempt
     ?conversation
     ?spend_observation
     ?vendor_total_tokens
     ?resolution_status
     ?cache_creation_input_tokens
     ?cache_read_input_tokens
     ~usage_missing
     ?usage_trust
     ?telemetry
     ()).payload

type append_failure =
  | Append_declined
  | Append_raised of string

let emit_cost_event
    ~(masc_root : string)
    ~(agent_name : string)
    ~(task_id : string option)
    ~(trace_id : string)
    ~(keeper_turn_id : int)
    ~(agent_core_turn_ordinal : int)
    ~(model : string)
    ~(input_tokens : int)
    ~(output_tokens : int)
    ~(cost_usd : float option)
    ~(usage_projection : Cost_ledger.usage_projection)
    ?operation_id
    ?response_id
    ?runtime_attempt
    ?conversation
    ?spend_observation
    ?vendor_total_tokens
    ?resolution_status
    ?(cache_creation_input_tokens : int option)
    ?(cache_read_input_tokens : int option)
    ?(usage_missing : bool = false)
    ?usage_trust
    ?(telemetry : Agent_core.Types.inference_telemetry option)
    () : (unit, append_failure) result =
  let store = Cost_ledger.store_of_masc_root masc_root in
  let assembled =
    assemble_cost_event_payload
      ~agent_name
      ~task_id
      ~trace_id
      ~keeper_turn_id
      ~agent_core_turn_ordinal
      ~model
      ~input_tokens
      ~output_tokens
      ~cost_usd
      ~usage_projection
      ?operation_id
      ?response_id
      ?runtime_attempt
      ?conversation
      ?spend_observation
      ?vendor_total_tokens
      ?resolution_status
      ?cache_creation_input_tokens
      ?cache_read_input_tokens
      ~usage_missing
      ?usage_trust
      ?telemetry
      ()
  in
  Otel_metric_store.inc_counter
    Otel_metric_store.metric_cost_ledger_status
    ~labels:
      [
        (label_provider, assembled.provider);
        (label_status, assembled.cost_status_label);
        (label_reason, assembled.cost_status_reason_label);
      ]
    ();
  record_cost_emit_source assembled.cost_usd_source;
  let entry = assembled.payload in
  let dropped detail =
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string MetricEmitDropped)
      ~labels:[(label_keeper, agent_name); (label_site, Keeper_metric_emit_dropped_site.(to_label Cost_event_write))]
      ();
    Log.Keeper.error "emit_cost_event: failed to write %s: %s"
      (Dated_jsonl.base_dir store) detail
  in
  (* The commit notice is what says the row is in the file. A row the append
     guard declined, or an append that raised before the row landed, is a row
     the ledger does not have; an exception after it landed (retention
     pruning) leaves it written. *)
  let landed = ref false in
  let result =
    match
      Dated_jsonl.append_notifying_commit store entry
        ~on_committed:(fun () -> landed := true)
    with
    | () -> Ok ()
    | exception (Eio.Cancel.Cancelled _ as e) -> raise e
    | exception Dated_jsonl.Append_guard_skipped ->
      dropped "the append guard declined the append";
      Error Append_declined
    | exception exn when !landed ->
      Log.Keeper.warn "emit_cost_event: wrote a row to %s, then: %s"
        (Dated_jsonl.base_dir store) (Printexc.to_string exn);
      Ok ()
    | exception exn ->
      let detail = Printexc.to_string exn in
      dropped detail;
      Error (Append_raised detail)
  in
  (match result with
   | Ok () -> Cost_ledger_row_signal.appended ~masc_root
   | Error _ -> ());
  result

(* Defined after the writer so these labels never stand for the telemetry
   fields the writer reads by the same names. *)
type request_cache_fields =
  { runtime_id : string option
  ; request_latency_ms : int option
  ; cache_creation_tokens : int option
  ; cache_read_tokens : int option
  ; cache_write_lifetime : Agent_core.Types.cache_write_lifetime option
  }

let request_cache_fields_of_json (json : Yojson.Safe.t) =
  let ( let* ) = Result.bind in
  match json with
  | `Assoc fields ->
    let invalid name expected =
      Error (Printf.sprintf "cost row field %s must be %s" name expected)
    in
    (* Fields every row of [cost_event_payload] carries, null or not. *)
    let written name =
      match List.assoc_opt name fields with
      | Some value -> Ok value
      | None -> Error (Printf.sprintf "cost row has no %s field" name)
    in
    let token_count name =
      let* value = written name in
      match value with
      | `Null -> Ok None
      | `Int count when count >= 0 -> Ok (Some count)
      | _ -> invalid name "a non-negative integer or null"
    in
    let* runtime_id =
      let* value = written runtime_id_field in
      match value with
      | `String runtime_id -> Ok (Some runtime_id)
      | `Null -> Ok None
      | _ -> invalid runtime_id_field "a string or null"
    in
    (* Written only when the transport measured a positive latency. *)
    let* request_latency_ms =
      match List.assoc_opt request_latency_ms_field fields with
      | None -> Ok None
      | Some (`Int latency_ms) when latency_ms > 0 -> Ok (Some latency_ms)
      | Some _ -> invalid request_latency_ms_field "a positive integer"
    in
    let* cache_creation_tokens = token_count cache_creation_tokens_field in
    let* cache_read_tokens = token_count cache_read_tokens_field in
    (* A row written before rows recorded the lifetime has no such field; it
       says nothing more than null does. *)
    let* cache_write_lifetime =
      match List.assoc_opt cache_write_lifetime_field fields with
      | None | Some `Null -> Ok None
      | Some (`String label) ->
        (match Agent_core.Types.cache_write_lifetime_of_string label with
         | Some lifetime -> Ok (Some lifetime)
         | None -> invalid cache_write_lifetime_field "a known lifetime label or null")
      | Some _ -> invalid cache_write_lifetime_field "a string or null"
    in
    Ok
      { runtime_id
      ; request_latency_ms
      ; cache_creation_tokens
      ; cache_read_tokens
      ; cache_write_lifetime
      }
  | _ -> Error "cost row must be a JSON object"
;;
