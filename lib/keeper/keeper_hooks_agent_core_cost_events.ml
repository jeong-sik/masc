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
       [agent_core_cost_unreported] rate means usage has no valid cost; \
       [reported_zero] is a usage record that carried a cost of zero (a free \
       model, a subscription call inside its limits, or a zero catalog price); \
       [missing_usage] rate points at the provider adapter not surfacing usage. \
       See #10318 and #13698."
    ()

let classify_cost_usd_source ~usage_missing ~cost_usd =
  if usage_missing then cost_label_usage_missing
  else
    match charge cost_usd with
    | Valid_charge cost when cost > 0. -> cost_source_computed
    | Valid_charge _ -> cost_source_reported_zero
    | Missing_charge | Invalid_charge -> cost_label_agent_core_cost_unreported

let record_cost_emit_source source =
  if not (String.equal source cost_source_computed) then
    Otel_metric_store.inc_counter cost_emit_source_metric
      ~labels:[ (label_source, source) ]
      ()

let cache_miss_input_tokens ~input_tokens ~cache_creation_input_tokens
    ~cache_read_input_tokens =
  match Prompt_cache_counts.make ~input:input_tokens
          ~read:cache_read_input_tokens ~write:cache_creation_input_tokens with
  | Some { read; write = Some write; _ } -> Some (input_tokens - read - write)
  | None | Some { write = None; _ } -> None

(* The fields a request row's cache facts are written under and read back
   from by [request_cache_fields_of_json]. *)
let runtime_id_field = "runtime_id"
let request_latency_ms_field = "request_latency_ms"
let cache_creation_tokens_field = "cache_creation_tokens"
let cache_read_tokens_field = "cache_read_tokens"
let cache_write_lifetime_field = "cache_write_lifetime"
let cache_default_ttl_field = "cache_default_ttl"

let valid_default (value : Agent_core.Types.cache_default_ttl) =
  match value with
  | Ttl_undeclared -> true
  | Ttl_seconds seconds -> Float.is_finite seconds && seconds > 0.
;;

(* Each response carries only the declaration frozen for its own request.
   A missing or damaged optional duration cannot erase the measured counts. *)
let default_fields (lifetime : Agent_core.Types.cache_write_lifetime option)
      (telemetry : Agent_core.Types.inference_telemetry option) =
  match lifetime, telemetry with
  | Some Provider_default, Some { cache_default_ttl = Some ttl; _ } when valid_default ttl ->
    [ cache_default_ttl_field, Agent_core.Types.cache_default_ttl_to_yojson ttl ]
  | Some (One_hour | Provider_default), _ | None, _ -> []
;;

let read_default fields (lifetime : Agent_core.Types.cache_write_lifetime option) =
  match lifetime, String_assoc.unique cache_default_ttl_field fields with
  | Some Provider_default, Some json ->
    (match Agent_core.Types.cache_default_ttl_of_yojson json with
     | Ok ttl when valid_default ttl -> Some ttl
     | Ok _ | Error _ -> None)
  | Some One_hour, _ | Some Provider_default, None | None, _ -> None
;;

(* What the gateway said one request spent, as the three ledger keys carry it.
   The label is the gateway's own, written as it arrived. *)
let gateway_spend_fields_value (spend : Agent_core.Types.reported_gateway_spend)
  : Gateway_spend_fields.t =
  { Gateway_spend_fields.billing_source = spend.Agent_core.Types.billing_source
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

let assemble ~partial_usage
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
    ?request_capture
    ?runtime_attempt
    ?conversation
    ?spend_observation
    ?vendor_total_tokens
    ?resolution_status
    ?terminal_usage_reported
    ?(cache_creation_input_tokens : int option)
    ?(cache_read_input_tokens : int option)
    ?(usage_missing : bool = false)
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
  let reported_cache_creation, reported_cache_read, rejected_cache_fields =
    if usage_missing && Option.is_none partial_usage then None, None, []
    else
      let input_tokens =
        match partial_usage with
        | Some (reading : Cost_ledger.observed_usage) -> reading.input
        | None -> Some input_tokens
      in
      match usage_projection, Agent_core.Types.cache_partition ~input_tokens telemetry with
      | Cost_ledger.Raw_observation _, Cache_rejected raw ->
          (* Keep the provider's surviving integers for inspection only.
             Putting them back into the top-level fields would turn a
             rejected partition into an apparently valid read-only hit. *)
          let evidence =
            match raw with
            | None -> []
            | Some counts ->
                [ cache_creation_tokens_field, Json_encode.int_opt counts.cache_creation_input_tokens
                ; cache_read_tokens_field, Json_encode.int_opt counts.cache_read_input_tokens ]
          in
          None, None, [ "rejected_cache_partition", `Assoc evidence ]
      | Cost_ledger.Raw_observation _, Cache_reported reported ->
          reported.cache_creation_input_tokens, reported.cache_read_input_tokens, []
      (* A resolved reading already carries optional cache counts. The
         terminal response can have a different split, or no usage at all. *)
      | (Cost_ledger.Resolved_delta | Cost_ledger.Resolved_attempt_delta _), _
      | Cost_ledger.Raw_observation _, Cache_unreported ->
          cache_creation_input_tokens, cache_read_input_tokens, []
  in
  let reported_charge = charge cost_usd in
  let cost_usd =
    match reported_charge with
    | Valid_charge amount -> Some amount
    | Missing_charge | Invalid_charge -> None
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
    Keeper_usage_trust.classify ~usage_reported:(not usage_missing) ~usage:usage_for_trust
  in
  let provider = runtime_lane_label in
  (* Request-level failures belong to that observation or attempt. A
     resolved conversation delta has its own evidence. *)
  let pricing_issues =
    match usage_projection, telemetry, cost_usd with
    | (Cost_ledger.Raw_observation _ | Cost_ledger.Resolved_attempt_delta _),
      Some t, None when not usage_missing -> t.pricing_issues
    | (Cost_ledger.Raw_observation _ | Cost_ledger.Resolved_attempt_delta _
      | Cost_ledger.Resolved_delta), (Some _ | None), (Some _ | None) -> []
  in
  let pricing_issues =
    match reported_charge with
    | Invalid_charge when not usage_missing ->
        let issue = Agent_core.Types.Invalid_provider_charge in
        if List.mem issue pricing_issues then pricing_issues else issue :: pricing_issues
    | Invalid_charge | Missing_charge | Valid_charge _ -> pricing_issues
  in
  let cost_status =
    cost_status_for_event ~usage_missing ~pricing_issues ~usage:usage_for_trust
  in
  (* #18460: when the response model is a runtime selector alias (e.g. "auto"),
     prefer the canonical model id from telemetry so downstream cost analysis
     can look up the actual model instead of the unresolved alias. *)
  let key_model_value =
    match canonical_model_id_of_telemetry telemetry with
    | Some canonical_id -> canonical_id
    | None -> model
  in
  let cost_status_label = cost_status_to_string cost_status in
  let cost_status_reason_label =
    match partial_usage with
    | Some _ -> "partial_usage"
    | None -> cost_status_reason cost_status
  in
  (* A partial reading may report cache counters but cannot use the
     compatibility zero to compute a remainder. *)
  let cache_token_fields =
    [ cache_creation_tokens_field, Json_encode.int_opt reported_cache_creation
    ; cache_read_tokens_field, Json_encode.int_opt reported_cache_read
    ; "cache_miss_input_tokens",
      if usage_missing then `Null
      else Json_encode.int_opt
          (cache_miss_input_tokens ~input_tokens ~cache_creation_input_tokens:reported_cache_creation
             ~cache_read_input_tokens:reported_cache_read)
    ]
  in
  (* The input outside the read prefix includes any writes. Its size
     needs only a read count, unless a reported write contradicts it. *)
  let non_cached_input_tokens =
    if usage_missing then `Null
    else match Prompt_cache_counts.make ~input:input_tokens
                 ~read:reported_cache_read ~write:reported_cache_creation with
      | Some counts -> `Int (counts.input - counts.read)
      | None -> `Null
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
  (* Digesting the first request may queue on a worker. That delay does
     not belong to the response or its start-to-start interval. *)
  let now = Time_compat.now () in
  let capture_fields =
    match usage_projection with
    | Cost_ledger.Raw_observation Runtime_usage_scope.Per_request ->
      (match runtime_attempt, request_capture with
       | Some _, Some capture -> Keeper_request_prefix.fields (Lazy.force capture)
       | None, _ | Some _, None -> [])
    | Raw_observation (Turn_total | Conversation_cumulative | Usage_scope_unavailable)
    | Resolved_attempt_delta _ | Resolved_delta -> []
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
  (* Only a single request can attest a lifetime. In particular a mixed
     allocation is not a one-hour request, even on older telemetry. *)
  let cache_write_lifetime =
    match usage_projection, telemetry with
    | Cost_ledger.Raw_observation Runtime_usage_scope.Per_request, Some t ->
      (* Never reconstruct a missing lifetime from a pricing bucket. *)
      let default_bucket : Agent_core.Types.cache_write_lifetime option =
        match t.cache_write_lifetime with
        | Some Provider_default -> Some Provider_default
        | Some One_hour | None -> None
      in
      Agent_core.Types.single_cache_write_lifetime
        ~total:reported_cache_creation ~requested:t.cache_write_lifetime
        ~default_bucket t.cache_write_breakdown
    | Raw_observation Per_request, None
    | Raw_observation (Turn_total | Conversation_cumulative | Usage_scope_unavailable), _
    | (Resolved_delta | Resolved_attempt_delta _), _ -> None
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
  let terminal_fields = match usage_projection, terminal_usage_reported with
    | Cost_ledger.Resolved_delta, Some reported -> [ "terminal_usage_reported", `Bool reported ]
    | Cost_ledger.Resolved_delta, None
    | (Cost_ledger.Raw_observation _ | Cost_ledger.Resolved_attempt_delta _), _ -> []
  in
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
  (* A turn retains its terminal response. An attempt reading can be
     settled later without access to the telemetry of that response. *)
  let telemetry_report =
    match usage_projection, telemetry with
    | _, Some _ -> [ "telemetry_reported", `Bool true ]
    | Cost_ledger.Resolved_delta, None -> [ "telemetry_reported", `Bool false ]
    | (Cost_ledger.Raw_observation _ | Cost_ledger.Resolved_attempt_delta _), None -> []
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
  let pricing_fields =
    match pricing_issues with
    | [] -> []
    | issues ->
      [ "pricing_issues", `List (List.map
          (fun issue -> `String (Agent_core.Types.pricing_issue_code issue)) issues) ]
  in
  let cost_usd_source = classify_cost_usd_source ~usage_missing ~cost_usd in
  let usage =
    match partial_usage, usage_projection, usage_missing with
    | Some reading, Cost_ledger.Raw_observation _, true ->
      Cost_ledger.Usage_partial reading
    | (None, (Raw_observation _ | Resolved_delta | Resolved_attempt_delta _), true)
    | (Some _, (Resolved_delta | Resolved_attempt_delta _), true) -> Cost_ledger.Usage_missing
    | (Some _ | None), (Raw_observation _ | Resolved_delta | Resolved_attempt_delta _), false ->
      (* The ledger's number is an amount to sum, so a row whose usage had no
         cost field adds nothing. That the cost was absent, and not reported
         as zero, is [cost_usd_source] and [cost_status] on the same row. *)
      Cost_ledger.Usage_reported
        { input_tokens
        ; output_tokens
        ; cost_usd = Option.value cost_usd ~default:0.0
        }
  in
  let trust_fields =
    match usage with
    | Cost_ledger.Usage_partial _ ->
      [ "usage_trust", `String "partial"
      ; "usage_anomaly", `Bool false
      ; "usage_anomaly_reasons", `List [] ]
    | Cost_ledger.Usage_missing | Cost_ledger.Usage_reported _ ->
      Keeper_usage_trust.json_fields usage_trust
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
         ; (cache_write_lifetime_field,
            Json_encode.option
              (fun lifetime -> `String (Agent_core.Types.cache_write_lifetime_to_string lifetime))
              cache_write_lifetime)
         ; ("non_cached_input_tokens", non_cached_input_tokens)
         ; (key_provider, `String runtime_lane_label)
         ; (key_cost_status, `String cost_status_label)
         ; (key_cost_status_reason, `String cost_status_reason_label)
         ; (key_cost_usd_source, `String cost_usd_source)
         (* Pricing-observation firewall: a usage-missing turn has no
            token or cost observation in the current row. *)
         ]
         @ pricing_fields
         @ default_fields cache_write_lifetime telemetry
         @ operation_fields
         @ attempt_fields
         @ capture_fields
         @ conversation_fields
         @ spend_observation_fields
         @ vendor_total_fields
         @ terminal_fields
         @ resolution_status_fields
         @ trust_fields
         @ cache_token_fields
         @ rejected_cache_fields
         @ wall_tok_s_fields
         @ upstream_provider_fields
         @ gateway_spend_fields
         @ telemetry_report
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

let assemble_cost_event_payload = assemble ~partial_usage:None

type reading =
  | Sample of Keeper_usage_resolution.sample option
  | Partial of Cost_ledger.observed_usage

let agent_core_scope = function
  | Sample None -> Runtime_usage_scope.Usage_scope_unavailable
  | Partial _ | Sample (Some _) -> Runtime_usage_scope.Per_request
;;

type append_failure =
  | Append_declined
  | Append_raised of string

let append_entry ~masc_root ~agent_name entry =
  let store = Cost_ledger.store_of_masc_root masc_root in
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

let retry_publication ~masc_root (r : Keeper_spend_publication.t) =
  append_entry ~masc_root ~agent_name:r.agent r.payload
;;

let publish ~masc_root ~agent_name (assembled : assembled_cost_event_payload) =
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
  append_entry ~masc_root ~agent_name assembled.payload
;;

let emit_cost_event
    ~(masc_root : string)
    ~(agent_name : string)
    ~(task_id : string option)
    ~(trace_id : string)
    ~(keeper_turn_id : int)
    ~(agent_core_turn_ordinal : int)
    ~(model : string)
    ~(usage : reading)
    ~(usage_projection : Cost_ledger.usage_projection)
    ?operation_id
    ?response_id
    ?request_capture
    ?runtime_attempt
    ?conversation
    ?spend_observation
    ?vendor_total_tokens
    ?resolution_status
    ?terminal_usage_reported
    ?(telemetry : Agent_core.Types.inference_telemetry option)
    () : (unit, append_failure) result =
  let usage, partial_usage =
    match usage with
    | Sample sample -> sample, None
    | Partial observed -> None, Some observed
  in
  let input_tokens, output_tokens, cost_usd, cache_creation_input_tokens, cache_read_input_tokens =
    match usage with
    | Some measured ->
      ( measured.input_tokens, measured.output_tokens, measured.cost_usd
      , measured.cache_creation_input_tokens, measured.cache_read_input_tokens )
    | None -> 0, 0, None, None, None
  in
  let assembled =
    assemble ~partial_usage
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
      ?request_capture
      ?runtime_attempt
      ?conversation
      ?spend_observation
      ?vendor_total_tokens
      ?resolution_status
      ?terminal_usage_reported
      ?cache_creation_input_tokens
      ?cache_read_input_tokens
      ~usage_missing:(Option.is_none usage)
      ?telemetry
      ()
  in
  publish ~masc_root ~agent_name assembled
;;

(* Defined after the writer so these labels never stand for the telemetry
   fields the writer reads by the same names. *)
type request_cache_fields =
  { runtime_id : string option
  ; request_capture : Keeper_request_prefix.t option
  ; request_latency_ms : int option
  ; cache_creation_tokens : int option
  ; cache_read_tokens : int option
  ; cache_default_ttl : Agent_core.Types.cache_default_ttl option
  ; cache_write_lifetime : Agent_core.Types.cache_write_lifetime option
  }

let request_cache_fields_of_json (json : Yojson.Safe.t) =
  let open Result.Syntax in
  match json with
  | `Assoc fields ->
    let invalid name expected =
      Error (Printf.sprintf "cost row field %s must be %s" name expected)
    in
    let optional name =
      match String_assoc.find name fields with
      | String_assoc.Missing -> Ok None
      | One value -> Ok (Some value)
      | Duplicate -> invalid name "unique"
    in
    (* Fields every row of [assemble_cost_event_payload] carries, null or not. *)
    let written name =
      let* value = optional name in
      match value with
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
    let* _ = optional "usage_projection" in
    let* _ = optional "usage_scope" in
    let* runtime_id =
      let* value = written runtime_id_field in
      match value with
      | `String runtime_id when String.trim runtime_id <> "" -> Ok (Some runtime_id)
      | `Null -> Ok None
      | _ -> invalid runtime_id_field "a string or null"
    in
    let* request_capture = Keeper_request_prefix.of_fields fields in
    (* Written only when the transport measured a positive latency. *)
    let* request_latency_ms =
      let* value = optional request_latency_ms_field in
      match value with
      | None -> Ok None
      | Some (`Int latency_ms) when latency_ms > 0 -> Ok (Some latency_ms)
      | Some _ -> invalid request_latency_ms_field "a positive integer"
    in
    let* cache_creation_tokens = token_count cache_creation_tokens_field in
    let* cache_read_tokens = token_count cache_read_tokens_field in
    (* Keep the raw ledger intact for diagnostics. Only interpret a cache
       partition attested by this response, independently of timing. *)
    let* missing = written "usage_missing" in
    let cache_read_tokens, cache_creation_tokens =
      match missing, Usage_counter_evidence.read ~reported:(missing = `Bool false) fields with
      | `Bool false, Trusted -> cache_read_tokens, cache_creation_tokens
      | _, (Trusted | Not_assessed | Missing | Partial | Untrusted _) -> None, None
    in
    (* A row written before rows recorded the lifetime has no such field; it
       says nothing more than null does. *)
    let* cache_write_lifetime =
      let* value = optional cache_write_lifetime_field in
      match value with
      | None | Some `Null -> Ok None
      | Some (`String label) ->
        (match Agent_core.Types.cache_write_lifetime_of_string label with
         | Some lifetime -> Ok (Some lifetime)
         | None -> invalid cache_write_lifetime_field "a known lifetime label or null")
      | Some _ -> invalid cache_write_lifetime_field "a string or null"
    in
    Ok
      { runtime_id
      ; request_capture
      ; request_latency_ms
      ; cache_creation_tokens
      ; cache_read_tokens
      ; cache_write_lifetime
      ; cache_default_ttl = read_default fields cache_write_lifetime
      }
  | _ -> Error "cost row must be a JSON object"
;;
