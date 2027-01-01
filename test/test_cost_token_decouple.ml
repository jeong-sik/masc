(** Usage validity is observational: provider counters and cost are retained.

    Before this decoupling, an invalid *token count* (e.g. a negative provider
    counter) forced the accounted [cost_usd] to 0.0 and the
    source label to an invalid-usage bucket, even when the provider reported a positive
    authoritative cost. That coupling could silently drop a provider observation
    from the primary ledger fields.

    These tests pin the decoupled contract on the assembled cost-ledger payload:

    - untrusted token usage + positive cost_usd => the positive cost is accounted
      ([cost_usd] field), [cost_status="reported"], [cost_usd_source="computed"],
      WHILE [usage_trust="untrusted"] is still surfaced (token-trust visibility
      preserved — only the COST coupling was removed).
    - invalid negative counters remain in the primary fields and carry anomaly
      provenance; they are not replaced with zero/null.
    - zero and arbitrarily large counters remain ordinary reported values. *)

open Alcotest

module H = Masc.Keeper_hooks_agent_core
module Cost_events = Masc.Keeper_hooks_agent_core_cost_events

let string_field payload key =
  match payload with
  | `Assoc fields -> (
      match List.assoc_opt key fields with
      | Some (`String s) -> s
      | Some other -> Alcotest.failf "%s not a string: %s" key (Yojson.Safe.to_string other)
      | None -> Alcotest.failf "%s absent from payload" key)
  | _ -> Alcotest.fail "payload not an object"

let float_field payload key =
  match payload with
  | `Assoc fields -> (
      match List.assoc_opt key fields with
      | Some (`Float f) -> f
      | Some (`Int i) -> float_of_int i
      | Some other -> Alcotest.failf "%s not a number: %s" key (Yojson.Safe.to_string other)
      | None -> Alcotest.failf "%s absent from payload" key)
  | _ -> Alcotest.fail "payload not an object"

let int_field payload key =
  match payload with
  | `Assoc fields -> (
      match List.assoc_opt key fields with
      | Some (`Int n) -> n
      | Some other -> Alcotest.failf "%s not an int: %s" key (Yojson.Safe.to_string other)
      | None -> Alcotest.failf "%s absent from payload" key)
  | _ -> Alcotest.fail "payload not an object"

let check_null_field payload key =
  match payload with
  | `Assoc fields ->
    (match List.assoc_opt key fields with
     | Some `Null -> ()
     | Some other ->
       Alcotest.failf "%s not null: %s" key (Yojson.Safe.to_string other)
     | None -> Alcotest.failf "%s absent from payload" key)
  | _ -> Alcotest.fail "payload not an object"

let check_absent_field payload key =
  match payload with
  | `Assoc fields ->
    check bool (key ^ " absent") true (Option.is_none (List.assoc_opt key fields))
  | _ -> Alcotest.fail "payload not an object"
;;

let payload
    ?telemetry
    ?(input_tokens = 0)
    ?(output_tokens = 0)
    ?(cache_creation_input_tokens = 0)
    ?(cache_read_input_tokens = 0)
    ?(usage_missing = false)
    ~cost_usd
    () =
  (Cost_events.assemble_cost_event_payload
    ~agent_name:"test_agent"
    ?telemetry
    ~task_id:None
    ~trace_id:"test-trace"
    ~keeper_turn_id:1
    ~agent_core_turn_ordinal:0
    ~model:"test-model"
    ~usage_projection:(Cost_ledger.Raw_observation Runtime_usage_scope.Per_request)
    ~input_tokens
    ~output_tokens
    ~cost_usd
    ~cache_creation_input_tokens
    ~cache_read_input_tokens
    ~usage_missing
    ()).Cost_events.payload

(* --- the decoupling: untrusted tokens must not drop a real reported cost --- *)

let test_untrusted_tokens_positive_cost_is_accounted () =
  let p =
    payload ~input_tokens:(-1) ~cost_usd:(Some 0.0123) ()
  in
  check (float 1e-9) "positive cost_usd is accounted, not masked to 0.0" 0.0123
    (float_field p "cost_usd");
  check string "cost_status reflects the reported cost" "reported"
    (string_field p "cost_status");
  check string "cost_usd_source labels the accounted cost as computed" "computed"
    (string_field p "cost_usd_source")

let test_untrusted_tokens_still_surface_trust () =
  (* Token-trust visibility is preserved: decoupling cost does NOT silence the
     usage_trust signal that operators alert on. *)
  let p =
    payload ~input_tokens:(-1) ~cost_usd:(Some 0.0123) ()
  in
  check string "usage_trust still surfaces untrusted" "untrusted"
    (string_field p "usage_trust")

(* --- invalid counters do not influence cost-source attribution --- *)

let test_untrusted_tokens_zero_cost_stays_zero () =
  let p =
    payload ~input_tokens:(-1) ~cost_usd:None ()
  in
  check (float 1e-9) "zero cost stays 0.0" 0.0 (float_field p "cost_usd");
  check string "cost source is independent of token validity"
    "agent_core_cost_unreported" (string_field p "cost_usd_source");
  check string "usage_trust still untrusted" "untrusted"
    (string_field p "usage_trust");
  check int "negative input remains visible" (-1) (int_field p "input_tokens")

(* --- a cost reported as zero is not a cost that was not reported -------- *)

let test_reported_zero_cost_is_reported () =
  (* A free model and a subscription call inside its limits answer with
     [usage.cost = 0]. The row says the usage carried that cost. *)
  let p =
    payload ~input_tokens:100 ~output_tokens:50 ~cost_usd:(Some 0.0)
      ()
  in
  check (float 1e-9) "reported zero is written as 0.0" 0.0
    (float_field p "cost_usd");
  check string "reported zero is a reported cost" "reported"
    (string_field p "cost_status");
  check string "reported zero names the usage's cost"
    "agent_core_reported_cost" (string_field p "cost_status_reason");
  check string "reported zero has its own source" "reported_zero"
    (string_field p "cost_usd_source")

let test_absent_cost_is_unreported () =
  let p =
    payload ~input_tokens:100 ~output_tokens:50 ~cost_usd:None
      ()
  in
  check (float 1e-9) "absent cost is written as 0.0" 0.0
    (float_field p "cost_usd");
  check string "absent cost is unreported" "agent_core_cost_unreported"
    (string_field p "cost_status");
  check string "absent cost keeps the unreported source"
    "agent_core_cost_unreported" (string_field p "cost_usd_source")

let test_invalid_charge_never_settles_a_zero () =
  let row ?telemetry ?(usage_missing=false) amount =
    payload ?telemetry ~usage_missing ~cost_usd:(Some amount)
      ()
    |> Yojson.Safe.to_string ~std:true |> Yojson.Safe.from_string
  in
  let issues json =
    Yojson.Safe.Util.(json |> member "pricing_issues" |> to_list |> List.map to_string)
  in
  let complete json = Cost_ledger.cost_reporting_of_json json = Cost_ledger.Cost_complete in
  List.iter (fun amount ->
    let json = row amount in
    check bool "invalid charge is readable" true (Result.is_ok (Cost_ledger.of_json json));
    check bool "zero counters cannot certify a rejected amount" false (complete json);
    check (list string) "rejection survives a JSON round trip"
      ["invalid_provider_charge"] (issues json);
    check string "no computed source" "agent_core_cost_unreported"
      (string_field json "cost_usd_source");
    check string "the issue prevents a no-token verdict" "agent_core_cost_unreported"
      (string_field json "cost_status_reason"))
    [-0.25; Float.nan; Float.infinity; Float.neg_infinity];
  let telemetry =
    { Agent_core.Types.default_inference_telemetry with
      pricing_issues = [Invalid_provider_charge; Inconsistent_token_counts] } in
  check (list string) "each reason is retained once"
    ["invalid_provider_charge"; "inconsistent_token_counts"] (issues (row ~telemetry (-1.)));
  let absent = row ~telemetry ~usage_missing:true Float.nan in
  check_null_field absent "cost_usd";
  check_absent_field absent "pricing_issues";
  check bool "missing usage cannot settle a charge" false (complete absent);
  let paid = payload ~input_tokens:(-1) ~cost_usd:(Some 1.) () in
  check bool "bad token counter does not erase payment evidence" true (complete paid);
  match paid with
  | `Assoc fields ->
    List.iter (fun extra ->
      check bool "duplicate charge declarations never settle" false
        (complete (`Assoc (extra :: fields))))
      ["cost_usd", `Float 1.; "cost_status", `String "reported";
       "cost_usd_source", `String "computed"; "cost_status_reason", `String "agent_core_reported_cost"]
  | _ -> fail "expected a ledger row"
;;

let test_unrepresentable_cost_keeps_its_reason () =
  let telemetry =
    { Agent_core.Types.default_inference_telemetry with pricing_issues = [Unrepresentable_cost] }
  in
  let p = payload ~telemetry ~input_tokens:1 ~output_tokens:2 ~cost_usd:None
      () in
  check string "cost remains unavailable" "agent_core_cost_unreported" (string_field p "cost_status");
  check (list string) "request-level reason" ["unrepresentable_cost"]
    Yojson.Safe.Util.(p |> member "pricing_issues" |> to_list |> List.map to_string)
;;

let test_zero_counters_after_pricing_failure () =
  let row pricing_issues cost_usd =
    let telemetry = { Agent_core.Types.default_inference_telemetry with pricing_issues } in
    payload ~telemetry ~input_tokens:0 ~output_tokens:0 ~cost_usd
      ()
  in
  let complete json = Cost_ledger.cost_reporting_of_json json = Cost_ledger.Cost_complete in
  List.iter (fun issue ->
    let json = row [issue] None in
    check string "zero counters do not certify a failed estimate" "agent_core_cost_unreported"
      (string_field json "cost_status_reason");
    check bool "ledger remains incomplete" false (complete json);
    check bool "explicit zero still settles the charge" true (complete (row [issue] (Some 0.))))
    Agent_core.Types.[Unreported_token_counts; Invalid_provider_charge; Inconsistent_token_counts];
  let no_tokens = row [] None in
  check bool "verified zero counters need no price" true (complete no_tokens);
  match no_tokens with
  | `Assoc fields ->
    let conflicting = `Assoc (("pricing_issues", `List [`String "invalid_provider_charge"]) :: fields) in
    check bool "inconsistent no-token receipt does not certify zero" false (complete conflicting)
  | _ -> fail "expected a ledger row"
;;

let test_cache_only_usage_distinguishes_zero_from_missing_cost () =
  List.iter
    (fun (cache_creation_input_tokens, cache_read_input_tokens) ->
      let row cost_usd =
        payload ~cache_creation_input_tokens ~cache_read_input_tokens ~cost_usd
          ()
      in
      let missing = row None and free = row (Some 0.0) in
      check string "cache-only usage without cost is unpriced"
        "agent_core_cost_unreported" (string_field missing "cost_status_reason");
      check string "cache-only usage with zero cost is reported"
        "reported" (string_field free "cost_status");
      check string "the zero remains explicit"
        "reported_zero" (string_field free "cost_usd_source"))
    [ 33, 0; 0, 33 ]

let test_zero_tokens_with_reported_zero_is_no_tokens () =
  let p =
    payload ~input_tokens:0 ~output_tokens:0 ~cost_usd:(Some 0.0)
      ()
  in
  check string "no tokens is not a billable call" "no_tokens"
    (string_field p "cost_status");
  let absent =
    payload ~input_tokens:0 ~output_tokens:0 ~cost_usd:None
      ()
  in
  check string "no tokens and no cost field is no_tokens too" "no_tokens"
    (string_field absent "cost_status")

let test_trusted_tokens_positive_cost_unchanged () =
  (* Regression guard: the always-trusted path is unaffected. *)
  let p =
    (Cost_events.assemble_cost_event_payload ~agent_name:"test_agent" ~task_id:None
      ~trace_id:"test-trace" ~keeper_turn_id:1 ~agent_core_turn_ordinal:0
      ~model:"test-model" ~usage_projection:(Cost_ledger.Raw_observation Runtime_usage_scope.Per_request)
      ~input_tokens:100 ~output_tokens:50 ~cost_usd:(Some 0.0042)
      ()).Cost_events.payload
  in
  check (float 1e-9) "trusted positive cost accounted" 0.0042
    (float_field p "cost_usd");
  check string "trusted positive cost => computed" "computed"
    (string_field p "cost_usd_source");
  check string "trusted positive cost => reported" "reported"
    (string_field p "cost_status");
  check int "zero-based AGENT_CORE ordinal is retained" 0
    (int_field p "agent_core_turn_ordinal")

let test_trusted_tokens_include_cache_delta () =
  let p =
    payload
      ~input_tokens:100
      ~output_tokens:50
      ~cache_creation_input_tokens:10
      ~cache_read_input_tokens:20
      ~cost_usd:(Some 0.0042)
      ()
  in
  check int "cache creation tokens are recorded" 10
    (int_field p "cache_creation_tokens");
  check int "cache read tokens are recorded" 20
    (int_field p "cache_read_tokens");
  check int "cache miss is derived from input minus read/write cache tokens" 70
    (int_field p "cache_miss_input_tokens")

let test_invalid_tokens_retain_cache_delta () =
  let p =
    payload
      ~input_tokens:(-1)
      ~output_tokens:50
      ~cache_creation_input_tokens:10
      ~cache_read_input_tokens:20
      ~cost_usd:None
      ()
  in
  check int "cache creation remains visible" 10
    (int_field p "cache_creation_tokens");
  check int "cache read remains visible" 20
    (int_field p "cache_read_tokens");
  check_null_field p "cache_miss_input_tokens";
  check_null_field p "non_cached_input_tokens"

let test_zero_and_large_counts_are_retained () =
  let zero =
    payload ~input_tokens:0 ~output_tokens:0 ~cost_usd:None
      ()
  in
  check int "zero input retained" 0 (int_field zero "input_tokens");
  check int "zero output retained" 0 (int_field zero "output_tokens");
  let large =
    payload ~input_tokens:2_000_000 ~output_tokens:3_000_000 ~cost_usd:None
      ()
  in
  check int "large input retained" 2_000_000 (int_field large "input_tokens");
  check int "large output retained" 3_000_000 (int_field large "output_tokens")

let test_missing_usage_is_explicit_null () =
  let missing =
    payload ~input_tokens:123 ~output_tokens:456 ~cost_usd:(Some 7.89)
      ~usage_missing:true ()
  in
  check_null_field missing "input_tokens";
  check_null_field missing "output_tokens";
  check_null_field missing "cost_usd";
  check_null_field missing "cache_creation_tokens";
  check_null_field missing "cache_read_tokens"

(* The turn-complete event carries both cache counts beside the input they
   are part of, so a reader can tell the part read from cache from the part
   processed fresh. Figures are e-masc-the-leader's turn 1853 (2026-09-25). *)
let test_turn_complete_carries_both_cache_counts () =
  let module R = Masc.Keeper_usage_resolution in
  let sample : R.sample =
    { input_tokens = 3_716_155
    ; output_tokens = 6_622
    ; cache_creation_input_tokens = Some 159_783
    ; cache_read_input_tokens = Some 3_556_362
    ; cost_usd = None
    }
  in
  let usage_resolution : R.t =
    { observation = Some sample
    ; basis = R.Per_request
    ; delta = Some sample
    ; status = R.Exact
    ; observed_at = 1_790_000_000.
    }
  in
  let keeper_name = "cache-count-probe" in
  let subscriber = "test-turn-complete-cache-counts" in
  let seen = ref None in
  Eio_main.run @@ fun _env ->
  Masc.Sse.subscribe_external ~may_read:(fun _ -> true) ~id:subscriber
    ~callback:(fun (ev : Masc.Sse.external_event) ->
      match ev.Masc.Sse.ext_payload with
      | `Assoc fields
        when List.assoc_opt "type" fields = Some (`String "keeper_turn_complete")
             && List.assoc_opt "name" fields = Some (`String keeper_name) ->
        seen := Some ev.Masc.Sse.ext_payload
      | _ -> ())
    ();
  Fun.protect
    ~finally:(fun () -> Masc.Sse.unsubscribe_external subscriber)
    (fun () ->
      H.broadcast_resolved_turn_complete ~keeper_name ~turn:1853
        ~tool_calls_made:30 ~total_turns:1852 ~usage_resolution
        ~wire_prompt_tokens:(Some (3_508, 66)));
  match !seen with
  | None -> fail "no keeper_turn_complete event was broadcast"
  | Some p ->
    check int "input" 3_716_155 (int_field p "input_tokens");
    check int "cache reads" 3_556_362 (int_field p "cache_read_tokens");
    check int "cache writes" 159_783 (int_field p "cache_creation_tokens");
    (* The turn's summed wire timings ride the same event. *)
    check int "kv reused" 3_508 (int_field p "cache_n");
    check int "prefilled" 66 (int_field p "prompt_n")

let test_native_decode_rate_uses_current_field_only () =
  let timings : Agent_core.Types.inference_timings =
    { prompt_n = None
    ; prompt_ms = None
    ; prompt_per_second = None
    ; predicted_n = Some 5
    ; predicted_ms = Some 100.0
    ; predicted_per_second = Some 50.0
    ; cache_n = None
    }
  in
  let telemetry : Agent_core.Types.inference_telemetry =
    { system_fingerprint = None
    ; timings = Some timings
    ; reasoning_tokens = None
    ; request_latency_ms = None
    ; peak_memory_gb = None
    ; provider_kind = None
    ; reasoning_effort = None
    ; canonical_model_id = None
    ; reported_model = None
    ; reported_token_usage = None
    ; invalid_cache_partition = false
    ; reported_cache_usage = None
    ; reasoning_source = None
    ; reasoning_prefix = None
    ; inline_content_replay = None
  ; response_replay = None
    ; effective_context_window = None
    ; cache_default_ttl = None
    ; cache_write_lifetime = None
  ; reported_gateway_spend = None
  ; cache_write_breakdown = None
    ; provider_internal_action_count = None
    ; ttfrc_ms = None
    ; prefill_ms = None
    ; upstream_provider = None
    ; pricing_issues = []
    ; total_token_mismatch = None
    ; tool_use_prompt_tokens = None
    }
  in
  let payload =
    (Cost_events.assemble_cost_event_payload
      ~agent_name:"test_agent"
      ~task_id:None
      ~trace_id:"test-trace"
      ~keeper_turn_id:1
      ~agent_core_turn_ordinal:0
      ~model:"test-model"
      ~usage_projection:(Cost_ledger.Raw_observation Runtime_usage_scope.Per_request)
      ~input_tokens:10
      ~output_tokens:5
      ~cost_usd:None
      ~telemetry
      ()).Cost_events.payload
  in
  check
    (float 1e-9)
    "current hardware decode field"
    50.0
    (float_field payload "hw_decode_tokens_per_second");
  check_absent_field payload "provider_tokens_per_second"
;;

(* llama-server/Ollama wire timings carry [cache_n] (KV-cache
   reused prompt tokens) and [prompt_n] (freshly prefilled prompt tokens).
   Both must land on the cost-ledger payload so the per-turn KV reuse ratio
   is reconstructible from the ledger alone. *)
let test_timings_cache_fields_land_on_payload () =
  let timings : Agent_core.Types.inference_timings =
    { prompt_n = Some 26
    ; prompt_ms = Some 709.5
    ; prompt_per_second = Some 36.6
    ; predicted_n = Some 512
    ; predicted_ms = Some 54893.4
    ; predicted_per_second = Some 9.3
    ; cache_n = Some 1741
    }
  in
  let telemetry : Agent_core.Types.inference_telemetry =
    { system_fingerprint = None
    ; timings = Some timings
    ; reasoning_tokens = None
    ; request_latency_ms = None
    ; peak_memory_gb = None
    ; provider_kind = None
    ; reasoning_effort = None
    ; canonical_model_id = None
    ; reported_model = None
    ; reported_token_usage = None
    ; invalid_cache_partition = false
    ; reported_cache_usage = None
    ; reasoning_source = None
    ; reasoning_prefix = None
    ; inline_content_replay = None
  ; response_replay = None
    ; effective_context_window = None
    ; cache_default_ttl = None
    ; cache_write_lifetime = None
  ; reported_gateway_spend = None
  ; cache_write_breakdown = None
    ; provider_internal_action_count = None
    ; ttfrc_ms = None
    ; prefill_ms = None
    ; upstream_provider = None
    ; pricing_issues = []
    ; total_token_mismatch = None
    ; tool_use_prompt_tokens = None
    }
  in
  let payload =
    (Cost_events.assemble_cost_event_payload
      ~agent_name:"test_agent"
      ~task_id:None
      ~trace_id:"test-trace"
      ~keeper_turn_id:1
      ~agent_core_turn_ordinal:0
      ~model:"qwen3.8-27b"
      ~usage_projection:(Cost_ledger.Raw_observation Runtime_usage_scope.Per_request)
      ~input_tokens:26
      ~output_tokens:512
      ~cost_usd:None
      ~telemetry
      ()).Cost_events.payload
  in
  check int "cache_n" 1741 (int_field payload "cache_n");
  check int "prompt_n" 26 (int_field payload "prompt_n")
;;

(* A request row names the lifetime its request asked cache writes to keep.
   The turn's resolved spend sums requests and names none. *)
let test_a_request_row_names_its_cache_lifetime () =
  let module T = Agent_core.Types in
  let telemetry =
    { T.default_inference_telemetry with T.cache_write_lifetime = Some T.One_hour }
  in
  let row ?telemetry usage_projection =
    (Cost_events.assemble_cost_event_payload ~agent_name:"keeper" ~task_id:None ~trace_id:"trace"
      ~keeper_turn_id:1 ~agent_core_turn_ordinal:0 ~model:"model"
      ~usage_projection ~input_tokens:10 ~output_tokens:1 ~cost_usd:None
      ?telemetry ()).Cost_events.payload
  in
  let request = Cost_ledger.Raw_observation Runtime_usage_scope.Per_request in
  check string "a request row names the hour its request asked for" "one_hour"
    (string_field (row ~telemetry request) "cache_write_lifetime");
  check_null_field (row request) "cache_write_lifetime";
  let declared =
    { telemetry with cache_write_lifetime = Some T.Provider_default
                   ; cache_default_ttl = Some (T.Ttl_seconds 300.) }
  in
  List.iter
    (fun scope ->
       let aggregate = row ~telemetry:declared scope in
       check_null_field aggregate "cache_write_lifetime";
       check_absent_field aggregate "cache_default_ttl")
    [ Cost_ledger.Resolved_delta; Raw_observation Turn_total
    ; Raw_observation Conversation_cumulative; Raw_observation Usage_scope_unavailable
    ; Resolved_attempt_delta
        { routing_run_id = "route"; runtime_id = "runtime"; lane_attempt_index = 1; reading_index = 0 } ];
  let writes ?(source = declared) regular hour extended rejected_fields =
    let cache_write_breakdown =
      Some { T.provider_default_input_tokens = regular; one_hour_input_tokens = hour
           ; twelve_hour_input_tokens = extended; rejected_fields }
    in
    let reported_cache_usage : T.reported_cache_usage option =
      Some { cache_creation_input_tokens = Some 6; cache_read_input_tokens = Some 3 }
    in
    row ~telemetry:{ source with cache_write_breakdown; reported_cache_usage } request
  in
  check string "the whole reported write used one hour" "one_hour"
    (string_field (writes 0 6 0 []) "cache_write_lifetime");
  check_absent_field (writes 0 6 0 []) "cache_default_ttl";
  List.iter
    (fun payload ->
       check_null_field payload "cache_write_lifetime";
       check_absent_field payload "cache_default_ttl";
       check int "mixed writes are still counted" 6 (int_field payload "cache_creation_tokens");
       check int "reads are independent" 3 (int_field payload "cache_read_tokens"))
    [ writes 1 5 0 []; writes 6 0 0 [ T.One_hour_bucket ]; writes 0 6 1 []
    ; writes 0 0 6 []; writes 0 3 0 []
    ; writes ~source:T.default_inference_telemetry 6 0 0 [] ];
  let module Provider = Agent_core.Llm_provider in
  let wire =
    {|{"id":"c","model":"model","choices":[{"message":{"content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":20,"completion_tokens":2,"prompt_tokens_details":{"cache_write_tokens":10,"cache_write_tokens_details":{"ttl_30m_tokens":10}}}}|}
  in
  let response =
    match Provider.Backend_openai_parse.parse_openai_response_result wire with
    | Ok response -> response
    | Error _ -> fail "expected OpenAI cache write response"
  in
  let config = Provider.Provider_config.make
      ~kind:OpenAI_compat ~provider_id:"openai" ~model_id:"model"
      ~base_url:"https://api.openai.com" ~request_path:"/v1/chat/completions"
      ~max_tokens:128 () in
  let response = Provider.Complete_common.patch_telemetry response ~config None in
  let fixed = row ?telemetry:response.telemetry request in
  check int "fixed-duration writes are still counted" 10 (int_field fixed "cache_creation_tokens");
  check_null_field fixed "cache_write_lifetime";
  check_absent_field fixed "cache_default_ttl"
;;

let test_upstream_provider_lands_on_request_rows_only () =
  let module T = Agent_core.Types in
  let telemetry =
    { T.default_inference_telemetry with T.upstream_provider = Some "Anthropic" }
  in
  let blank_telemetry =
    { T.default_inference_telemetry with T.upstream_provider = Some "   " }
  in
  let row ?telemetry usage_projection =
    (Cost_events.assemble_cost_event_payload ~agent_name:"keeper" ~task_id:None ~trace_id:"trace"
      ~keeper_turn_id:1 ~agent_core_turn_ordinal:0 ~model:"model"
      ~usage_projection ~input_tokens:10 ~output_tokens:1 ~cost_usd:None
      ?telemetry ()).Cost_events.payload
  in
  let request = Cost_ledger.Raw_observation Runtime_usage_scope.Per_request in
  let attempt =
    Cost_ledger.Resolved_attempt_delta
      { routing_run_id = "run-1"
      ; lane_attempt_index = 0
      ; runtime_id = "runtime-1"
      ; reading_index = 0
      }
  in
  check string "raw observation records upstream_provider" "Anthropic"
    (string_field (row ~telemetry request) "upstream_provider");
  check string "attempt delta records upstream_provider" "Anthropic"
    (string_field (row ~telemetry attempt) "upstream_provider");
  check_absent_field (row request) "upstream_provider";
  check_absent_field (row ~telemetry:blank_telemetry request) "upstream_provider";
  check_absent_field (row ~telemetry Cost_ledger.Resolved_delta) "upstream_provider";
  (* Keeper-facing runtime telemetry JSON must redact upstream_provider to null. *)
  check_null_field (H.inference_telemetry_to_runtime_json telemetry) "upstream_provider"
;;

(* A gateway's own spend belongs to the row that observes one request. A turn
   total, a conversation total or a resolved delta that repeated it would be
   counted again by a reader that adds the request rows. *)
let test_gateway_spend_lands_on_request_rows_only () =
  let module T = Agent_core.Types in
  let telemetry =
    { T.default_inference_telemetry with
      T.reported_gateway_spend =
        Some
          { T.billing_source = Some "go-plus"
          ; list_cost_usd = Some 3.03e-05
          ; allowance_usd = Some 3.636e-05
          }
    }
  in
  let row ?(usage_missing = false) ?telemetry usage_projection =
    (Cost_events.assemble_cost_event_payload ~agent_name:"keeper" ~task_id:None ~trace_id:"trace"
      ~keeper_turn_id:1 ~agent_core_turn_ordinal:0 ~model:"model"
      ~usage_projection ~input_tokens:10 ~output_tokens:1 ~cost_usd:None
      ~usage_missing ?telemetry ()).Cost_events.payload
  in
  let request = Cost_ledger.Raw_observation Runtime_usage_scope.Per_request in
  let attempt =
    Cost_ledger.Resolved_attempt_delta
      { routing_run_id = "run-1"
      ; lane_attempt_index = 0
      ; runtime_id = "runtime-1"
      ; reading_index = 0
      }
  in
  let read json =
    match Gateway_spend_fields.of_json json with
    | Ok reported -> reported
    | Error detail -> Alcotest.failf "the row did not read back: %s" detail
  in
  (match read (row ~telemetry request) with
   | Some
       { Gateway_spend_fields.billing_source = Some "go-plus"
       ; list_cost_usd = Some list_cost
       ; allowance_usd = Some allowance
       } ->
     check (float 0.0) "list cost reads back" 3.03e-05 list_cost;
     check (float 0.0) "allowance reads back" 3.636e-05 allowance
   | Some _ | None -> Alcotest.fail "the request row did not carry the gateway spend");
  let carries_nothing label json =
    check bool label true (Option.is_none (read json))
  in
  carries_nothing "a request that reported no gateway spend" (row request);
  carries_nothing "a turn total" (row ~telemetry (Cost_ledger.Raw_observation Runtime_usage_scope.Turn_total));
  carries_nothing "a conversation total"
    (row ~telemetry (Cost_ledger.Raw_observation Runtime_usage_scope.Conversation_cumulative));
  carries_nothing "a resolved delta" (row ~telemetry Cost_ledger.Resolved_delta);
  carries_nothing "a resolved attempt delta" (row ~telemetry attempt);
  carries_nothing "a request whose usage is missing" (row ~usage_missing:true ~telemetry request);
  (* The keys are on every row, null when there is nothing to say. *)
  check_null_field (row ~telemetry Cost_ledger.Resolved_delta) Gateway_spend_fields.allowance_usd_key;
  check_null_field (row request) Gateway_spend_fields.billing_source_key
;;

(* What a request row writes about its cache reads back as written. A row from
   before rows recorded the lifetime reads as unrecorded, not as a default. *)
let test_request_cache_fields_read_back_as_written () =
  let module T = Agent_core.Types in
  let module E = Masc.Keeper_hooks_agent_core_cost_events in
  let telemetry =
    { T.default_inference_telemetry with
      T.cache_write_lifetime = Some T.One_hour
    ; request_latency_ms = Some 1_250
    }
  in
  let reserved = Masc.Keeper_reply_capture.mint_id () in
  let row usage_projection =
    (Cost_events.assemble_cost_event_payload ~agent_name:"keeper" ~task_id:None ~trace_id:"trace"
      ~keeper_turn_id:1 ~agent_core_turn_ordinal:0 ~model:"model"
      ~usage_projection ~request_capture:(lazy (Masc.Keeper_request_prefix.unpaired reserved)) ~runtime_attempt:("routing-run", "runtime-a", 0)
      ~input_tokens:100 ~output_tokens:1 ~cost_usd:None
      ~cache_creation_input_tokens:30 ~cache_read_input_tokens:60 ~telemetry ()).Cost_events.payload
  in
  let request_row () =
    row (Cost_ledger.Raw_observation Runtime_usage_scope.Per_request)
  in
  let read json =
    match E.request_cache_fields_of_json json with
    | Ok fields -> fields
    | Error detail -> Alcotest.failf "the row did not read back: %s" detail
  in
  let replace_lifetime value = function
    | `Assoc fields ->
      let rest = List.remove_assoc "cache_write_lifetime" fields in
      (match value with
       | Some value -> `Assoc (("cache_write_lifetime", value) :: rest)
       | None -> `Assoc rest)
    | other -> other
  in
  let request = read (request_row ()) in
  check bool "only a request count can carry an archive reservation" true
    (Option.exists (fun observed ->
       Masc.Keeper_reply_capture.equal_id reserved (Masc.Keeper_request_prefix.id observed))
       request.E.request_capture);
  List.iter
    (fun projection ->
       check bool "an aggregate cannot name a request" true
         (Option.is_none (read (row projection)).E.request_capture))
    [ Cost_ledger.Resolved_delta; Raw_observation Turn_total; Raw_observation Conversation_cumulative
    ; Raw_observation Usage_scope_unavailable ];
  let altered ?(duplicate = false) key value =
    match request_row () with
    | `Assoc fields ->
      `Assoc ((key, value) :: (if duplicate then fields else List.remove_assoc key fields))
    | _ -> fail "a row must be an object"
  in
  let suppressed key value =
    let fields = read (altered key value) in
    check (pair (option int) (option int)) key (None, None)
      (fields.E.cache_read_tokens, fields.E.cache_creation_tokens);
    check (option int) "a counter issue does not erase latency" (Some 1_250)
      fields.E.request_latency_ms
  in
  suppressed "usage_trust" (`String "untrusted");
  suppressed "usage_trust" `Null;
  let legacy = match request_row () with
    | `Assoc fields -> read (`Assoc (List.remove_assoc "usage_trust" fields))
    | _ -> fail "a row must be an object"
  in
  check (option int) "an unassessed partition stays unknown" None legacy.E.cache_read_tokens;
  suppressed "usage_anomaly" (`Bool true);
  suppressed "usage_missing" (`Bool true);
  suppressed "cache_read_tokens" (`Int 71);
  suppressed "cache_creation_tokens" (`Int max_int);
  check (option int) "a real zero read survives" (Some 0)
    (read (altered "cache_read_tokens" (`Int 0))).E.cache_read_tokens;
  List.iter
    (fun (name, value) ->
       check bool ("a repeated " ^ name) true
         (Result.is_error (E.request_cache_fields_of_json (altered ~duplicate:true name value))))
    [ "usage_scope", `String "per_request"; "usage_projection", `String "raw_observation"
    ; "runtime_id", `String "runtime-a"; "cache_read_tokens", `Int 60
    ; "cache_creation_tokens", `Null; "request_latency_ms", `Int 10
    ; "request_capture_id", Masc.Keeper_reply_capture.id_to_json reserved
    ; "cache_write_lifetime", `Null ];
  check bool "an arbitrary string cannot identify a capture" true
    (Result.is_error (E.request_cache_fields_of_json (altered "request_capture_id" (`String "bad"))));
  check (option string) "the runtime that answered" (Some "runtime-a")
    request.E.runtime_id;
  check (option int) "the measured latency" (Some 1_250) request.E.request_latency_ms;
  check (option int) "the tokens written" (Some 30) request.E.cache_creation_tokens;
  check (option int) "the tokens read" (Some 60) request.E.cache_read_tokens;
  check bool "the hour the request asked for" true
    (request.E.cache_write_lifetime = Some T.One_hour);
  let settled = read (row Cost_ledger.Resolved_delta) in
  check (option string) "a resolved row names no runtime" None settled.E.runtime_id;
  check bool "nor a lifetime" true (Option.is_none settled.E.cache_write_lifetime);
  check bool "a row from before the lifetime was recorded leaves it unrecorded" true
    (Option.is_none
       (read (replace_lifetime None (request_row ()))).E.cache_write_lifetime);
  check bool "a label no writer uses is refused" true
    (Result.is_error
       (E.request_cache_fields_of_json
          (replace_lifetime (Some (`String "forever")) (request_row ()))))
;;

let test_response_and_settlement_accounting () =
  let response ?telemetry id ~creation ~read ~input ~missing projection =
    (Cost_events.assemble_cost_event_payload ~agent_name:"keeper" ~task_id:None ~trace_id:"trace"
      ~keeper_turn_id:7 ~agent_core_turn_ordinal:2 ~model:"model"
      ?telemetry ~response_id:id ~usage_projection:projection
      ~runtime_attempt:("routing-run", "runtime-a", 1)
      ~input_tokens:input ~output_tokens:12 ~cost_usd:None
      ~cache_creation_input_tokens:creation ~cache_read_input_tokens:read
      ~usage_missing:missing ()).Cost_events.payload
  in
  let raw = response "reply-1" ~creation:20 ~read:70 ~input:100 ~missing:false
      (Cost_ledger.Raw_observation Runtime_usage_scope.Per_request) in
  check string "raw observation links to the exact response" "reply-1"
    (string_field raw "response_id");
  check int "cache writes are newly processed input too" 30
    (int_field raw "non_cached_input_tokens");
  check int "cache misses remain a separate measurement" 10
    (int_field raw "cache_miss_input_tokens");
  let settled = response "reply-1" ~creation:20 ~read:70 ~input:100 ~missing:false
      Cost_ledger.Resolved_delta in
  check_null_field settled "response_id";
  List.iter (check_null_field settled)
    [ "routing_run_id"; "runtime_id"; "lane_attempt_index" ];
  check string "response joins its lane walk" "routing-run"
    (string_field raw "routing_run_id");
  check string "actual runtime rather than assignment alias" "runtime-a"
    (string_field raw "runtime_id");
  check int "response retains failed or successful attempt index" 1
    (int_field raw "lane_attempt_index");
  check string "settlement is never disguised as another response" "resolved_delta"
    (string_field settled "usage_projection");
  check string "a raw row says what its counts cover" "per_request"
    (string_field raw "usage_scope");
  check_null_field settled "usage_scope";
  let rejected =
    let module T = Agent_core.Types in
    let telemetry =
      T.with_reported_cache_usage ~cache_creation_input_tokens:None
        ~cache_read_input_tokens:(Some 100) None
    in
    { telemetry with invalid_cache_partition = true }
  in
  let observed projection =
    response ~telemetry:rejected "bad" ~creation:20 ~read:70 ~input:100 ~missing:false projection
  in
  let broken = observed (Cost_ledger.Raw_observation Runtime_usage_scope.Per_request) in
  List.iter (check_null_field broken)
    [ "cache_read_tokens"; "cache_creation_tokens"; "non_cached_input_tokens"; "cache_miss_input_tokens" ];
  List.iter (fun projection ->
      let aggregate = observed projection in
      check_absent_field aggregate "rejected_cache_partition";
      check int "terminal rejection cannot erase settled reads" 70
        (int_field aggregate "cache_read_tokens");
      check int "settled writes survive" 20 (int_field aggregate "cache_creation_tokens");
      check int "settlement has its own input" 30 (int_field aggregate "non_cached_input_tokens"))
    [ Cost_ledger.Resolved_delta
    ; Resolved_attempt_delta { routing_run_id = "routing-run"; runtime_id = "runtime-a"
                             ; lane_attempt_index = 1; reading_index = 0 } ];
  let missing = response "reply-2" ~creation:0 ~read:0 ~input:0 ~missing:true
      (Cost_ledger.Raw_observation Runtime_usage_scope.Per_request) in
  check string "missing usage still has response identity" "reply-2"
    (string_field missing "response_id");
  check_null_field missing "non_cached_input_tokens";
  let invalid = response "reply-3" ~creation:40 ~read:70 ~input:100 ~missing:false
      (Cost_ledger.Raw_observation Runtime_usage_scope.Per_request) in
  check_null_field invalid "non_cached_input_tokens";
  let cached = response "reply-4" ~creation:0 ~read:100 ~input:100 ~missing:false
      (Cost_ledger.Raw_observation Runtime_usage_scope.Per_request) in
  check int "fully cached input is a reported zero" 0
    (int_field cached "non_cached_input_tokens")

(* A raw row keeps the scope of its counts through the wire. *)
let raw_row scope =
  { Cost_ledger.agent = "keeper"
  ; task_id = None
  ; model = "model"
  ; usage = Cost_ledger.Usage_reported { input_tokens = 900; output_tokens = 7; cost_usd = 0.0 }
  ; usage_projection = Cost_ledger.Raw_observation scope
  ; timestamp = "2026-09-25T00:00:00Z"
  ; ts_unix = 1790294400.0
  ; source =
      Cost_ledger.Auto_trajectory
        { trace_id = "trace"; keeper_turn_id = 3; agent_core_turn_ordinal = 1 }
  }
;;

let decoded_projection json =
  match Cost_ledger.of_json json with
  | Ok row -> row.Cost_ledger.usage_projection
  | Error error -> failf "cost row: %s" (Cost_ledger.decode_error_to_string error)
;;

let without_field key = function
  | `Assoc fields -> `Assoc (List.remove_assoc key fields)
  | json -> json
;;

let test_raw_rows_carry_their_scope () =
  List.iter
    (fun scope ->
       match decoded_projection (Cost_ledger.to_json (raw_row scope)) with
       | Cost_ledger.Raw_observation decoded ->
         check string "scope survives the wire"
           (Runtime_usage_scope.to_string scope)
           (Runtime_usage_scope.to_string decoded)
       | Cost_ledger.Resolved_delta -> fail "a raw row decoded as a resolved delta"
       | Cost_ledger.Resolved_attempt_delta _ ->
         fail "a raw row decoded as an attempt's resolved delta")
    Runtime_usage_scope.all
;;

(* A raw row that does not say what its counts cover cannot be read; it is
   rejected, not given a guessed scope. *)
let test_a_raw_row_without_a_scope_is_rejected () =
  let unscoped =
    without_field "usage_scope"
      (Cost_ledger.to_json (raw_row Runtime_usage_scope.Per_request))
  in
  match Cost_ledger.of_json unscoped with
  | Error _ -> ()
  | Ok _ -> fail "a raw row without a scope was accepted"
;;

(* A resolved delta is one Keeper turn's spend; a scope on it is a row this
   build did not write. *)
let test_a_resolved_row_with_a_scope_is_rejected () =
  let resolved =
    match Cost_ledger.to_json { (raw_row Runtime_usage_scope.Per_request) with
                                usage_projection = Cost_ledger.Resolved_delta } with
    | `Assoc fields ->
      `Assoc (("usage_scope", `String "turn_total") :: List.remove_assoc "usage_scope" fields)
    | json -> json
  in
  match Cost_ledger.of_json resolved with
  | Error _ -> ()
  | Ok _ -> fail "a resolved row carrying a scope was accepted"
;;

let attempt_row =
  { (raw_row Runtime_usage_scope.Per_request) with
    usage_projection =
      Cost_ledger.Resolved_attempt_delta
        { routing_run_id = "run-before-restart"
        ; lane_attempt_index = 2
        ; runtime_id = "runtime-before-restart"
        ; reading_index = 1
        }
  }
;;

(* An attempt's resolved reading names its attempt, the runtime that ran it
   and its position, and a caller's field of the same name cannot rename
   them. *)
let test_an_attempt_row_round_trips_its_reading () =
  let json =
    Cost_ledger.to_json
      ~extra_fields:
        [ "lane_attempt_index", `Int 9
        ; "routing_run_id", `String "other-run"
        ; "runtime_id", `String "other-runtime"
        ]
      attempt_row
  in
  check int "the row's own attempt" 2 (int_field json "lane_attempt_index");
  check string "the row's own run" "run-before-restart"
    (Yojson.Safe.Util.(json |> member "routing_run_id" |> to_string));
  check string "the row's own runtime" "runtime-before-restart"
    (Yojson.Safe.Util.(json |> member "runtime_id" |> to_string));
  check int "its reading" 1 (int_field json "reading_index");
  check_null_field json "usage_scope";
  match decoded_projection json with
  | Cost_ledger.Resolved_attempt_delta
      { routing_run_id; lane_attempt_index; runtime_id; reading_index } ->
    check (triple string int int) "the reading survives the wire"
      ("run-before-restart", 2, 1)
      (routing_run_id, lane_attempt_index, reading_index);
    check string "the runtime survives the wire" "runtime-before-restart" runtime_id
  | Cost_ledger.Raw_observation _ | Cost_ledger.Resolved_delta ->
    fail "an attempt row decoded as another projection"
;;

(* A server that restarts during a turn runs its attempts again from lane
   index 0, and an official client numbers its turns from 1 again, so two
   attempts can share the lane index, the ordinal and the reading position.
   The run that made each attempt keeps their rows apart: a reader drops both
   rows of a shared key. *)
let test_attempts_of_two_runs_have_distinct_keys () =
  let after_restart =
    { attempt_row with
      usage_projection =
        Cost_ledger.Resolved_attempt_delta
          { routing_run_id = "run-after-restart"
          ; lane_attempt_index = 2
          ; runtime_id = "runtime-before-restart"
          ; reading_index = 1
          }
    }
  in
  match Cost_ledger.inference_key attempt_row, Cost_ledger.inference_key after_restart with
  | Some before, Some after ->
    check bool "distinct keys" true (Cost_ledger.compare_inference_key before after <> 0)
  | None, _ | _, None -> fail "an attempt row has no inference key"
;;

let test_an_attempt_row_without_its_run_is_refused () =
  match Cost_ledger.of_json (without_field "routing_run_id" (Cost_ledger.to_json attempt_row)) with
  | Error _ -> ()
  | Ok _ -> fail "an attempt row without its run was accepted"
;;

let test_an_attempt_row_without_its_reading_is_rejected () =
  match Cost_ledger.of_json (without_field "reading_index" (Cost_ledger.to_json attempt_row)) with
  | Error _ -> ()
  | Ok _ -> fail "an attempt row without its reading was accepted"
;;

(* A reading counts for the runtime that made it, so a row that does not
   name that runtime cannot be read. *)
let test_an_attempt_row_without_its_runtime_is_refused () =
  match Cost_ledger.of_json (without_field "runtime_id" (Cost_ledger.to_json attempt_row)) with
  | Error _ -> ()
  | Ok _ -> fail "an attempt row without its runtime was accepted"
;;

let test_a_manual_attempt_row_is_rejected () =
  match
    Cost_ledger.of_json
      (Cost_ledger.to_json { attempt_row with source = Cost_ledger.Manual_cli })
  with
  | Error _ -> ()
  | Ok _ -> fail "a manual row claimed an attempt reading"
;;

(* The turn's settlement pairs with its decision by turn and ordinal. An
   attempt reading of the same turn and ordinal is a different spend and
   must not land in that pair. *)
let test_an_attempt_reading_keys_apart_from_the_turn () =
  let turn_row = { attempt_row with usage_projection = Cost_ledger.Resolved_delta } in
  match Cost_ledger.inference_key turn_row, Cost_ledger.inference_key attempt_row with
  | Some turn_key, Some attempt_key ->
    check bool "two keys" true (Cost_ledger.compare_inference_key turn_key attempt_key <> 0)
  | None, _ | _, None -> fail "an auto row has no key"
;;

let test_unreported_wire_cache_is_null_not_zero () =
  let ollama_json =
    {|{"model":"qwen3:8b","done":true,"done_reason":"stop","message":{"role":"assistant","content":"ok"},"prompt_eval_count":100,"eval_count":20}|}
  in
  let ollama_resp =
    match Llm_provider.Backend_ollama.parse_ollama_response_with_json ollama_json with
    | Ok (_, resp) -> resp
    | Error err -> failf "ollama parse: %s" (Llm_provider.Backend_ollama.response_error_message err)
  in
  let ollama_usage = Option.get ollama_resp.usage in
  let raw_ollama_payload =
    (Cost_events.assemble_cost_event_payload
      ~agent_name:"keeper"
      ~task_id:None
      ~trace_id:"trace-ollama"
      ~keeper_turn_id:1
      ~agent_core_turn_ordinal:0
      ~model:ollama_resp.model
      ~usage_projection:(Cost_ledger.Raw_observation Runtime_usage_scope.Per_request)
      ~input_tokens:ollama_usage.input_tokens
      ~output_tokens:ollama_usage.output_tokens
      ~cost_usd:None
      ?cache_creation_input_tokens:
        (Agent_core.Types.reported_cache_creation_input_tokens ollama_resp)
      ?cache_read_input_tokens:
        (Agent_core.Types.reported_cache_read_input_tokens ollama_resp)
      ?telemetry:ollama_resp.telemetry
      ()).Cost_events.payload
  in
  check int "ollama input tokens" 100 (int_field raw_ollama_payload "input_tokens");
  check int "ollama output tokens" 20 (int_field raw_ollama_payload "output_tokens");
  check_null_field raw_ollama_payload "cache_creation_tokens";
  check_null_field raw_ollama_payload "cache_read_tokens";
  check_null_field raw_ollama_payload "cache_miss_input_tokens";
  check_null_field raw_ollama_payload "non_cached_input_tokens";
  let settled_ollama_payload =
    (Cost_events.assemble_cost_event_payload
      ~agent_name:"keeper"
      ~task_id:None
      ~trace_id:"trace-ollama"
      ~keeper_turn_id:1
      ~agent_core_turn_ordinal:0
      ~model:ollama_resp.model
      ~usage_projection:Cost_ledger.Resolved_delta
      ~input_tokens:ollama_usage.input_tokens
      ~output_tokens:ollama_usage.output_tokens
      ~cost_usd:None
      ?cache_creation_input_tokens:(Agent_core.Types.reported_cache_creation_input_tokens ollama_resp)
      ?cache_read_input_tokens:(Agent_core.Types.reported_cache_read_input_tokens ollama_resp)
      ?telemetry:ollama_resp.telemetry
      ()).Cost_events.payload
  in
  check_null_field settled_ollama_payload "cache_creation_tokens";
  check_null_field settled_ollama_payload "cache_read_tokens";
  check_null_field settled_ollama_payload "cache_miss_input_tokens";
  check_null_field settled_ollama_payload "non_cached_input_tokens";
  let settled ?write read =
    (Cost_events.assemble_cost_event_payload
      ~agent_name:"keeper" ~task_id:None ~trace_id:"stream"
      ~keeper_turn_id:1 ~agent_core_turn_ordinal:0 ~model:"model"
      ~usage_projection:Cost_ledger.Resolved_delta
      ~input_tokens:100 ~output_tokens:20 ~cost_usd:None
      ?cache_creation_input_tokens:write ~cache_read_input_tokens:read
      ?telemetry:ollama_resp.telemetry ()).Cost_events.payload
  in
  let partial = settled 20 in
  check int "terminal telemetry cannot mask a resolved cache read" 20
    (int_field partial "cache_read_tokens");
  check int "input outside the read prefix includes possible writes" 80
    (int_field partial "non_cached_input_tokens");
  check_null_field partial "cache_miss_input_tokens";
  check int "a measured zero write makes the remainder known" 80
    (int_field (settled ~write:0 20) "cache_miss_input_tokens");
  List.iter (fun row ->
    check_null_field row "non_cached_input_tokens";
    check_null_field row "cache_miss_input_tokens")
    [ settled ~write:1 100; settled ~write:max_int 20; settled ~write:0 101 ];
  let openai_zero_json =
    {|{"id":"c1","model":"glm-5.3","choices":[{"index":0,"finish_reason":"stop","message":{"content":"ok"}}],"usage":{"prompt_tokens":100,"completion_tokens":20,"prompt_tokens_details":{"cached_tokens":0}}}|}
  in
  let openai_zero_resp =
    match Llm_provider.Backend_openai_parse.parse_openai_response_result openai_zero_json with
    | Ok resp -> resp
    | Error _ -> fail "openai zero parse failed"
  in
  let openai_zero_usage = Option.get openai_zero_resp.usage in
  let openai_zero_payload =
    (Cost_events.assemble_cost_event_payload
      ~agent_name:"keeper"
      ~task_id:None
      ~trace_id:"trace-openai"
      ~keeper_turn_id:2
      ~agent_core_turn_ordinal:0
      ~model:openai_zero_resp.model
      ~usage_projection:(Cost_ledger.Raw_observation Runtime_usage_scope.Per_request)
      ~input_tokens:openai_zero_usage.input_tokens
      ~output_tokens:openai_zero_usage.output_tokens
      ~cost_usd:None
      ?cache_creation_input_tokens:
        (Agent_core.Types.reported_cache_creation_input_tokens openai_zero_resp)
      ?cache_read_input_tokens:
        (Agent_core.Types.reported_cache_read_input_tokens openai_zero_resp)
      ?telemetry:openai_zero_resp.telemetry
      ()).Cost_events.payload
  in
  check_null_field openai_zero_payload "cache_creation_tokens";
  check int "reported zero cache read stays 0" 0
    (int_field openai_zero_payload "cache_read_tokens");
  (* The read prefix is known to be empty. Writes were not reported. *)
  check_null_field openai_zero_payload "cache_miss_input_tokens";
  check int "reported zero cache read yields 100 non-cached" 100
    (int_field openai_zero_payload "non_cached_input_tokens");
  let claude_turn_resp ?cache_creation ?cache_read () =
    let turn_total : Runtime_claude_turn.turn_usage =
      { input_tokens = 120
      ; output_tokens = 30
      ; cache_creation_input_tokens = Option.value cache_creation ~default:0
      ; cache_read_input_tokens = Option.value cache_read ~default:0
      ; reported_cache_creation_input_tokens = cache_creation
      ; reported_cache_read_input_tokens = cache_read
      }
    in
    Masc.Keeper_claude_code_runtime.For_testing.answer_of_turn
      { session_id = "session-claude"
      ; turn_id = "turn-claude"
      ; model = "claude-sonnet-4-6"
      ; text = "ok"
      ; dynamic_tool_calls = 0
      ; subscription =
          { authentication = Claude_ai; subscription_type = None; api_provider = First_party }
      ; resumed = false
      ; usage = { latest_request_input = None; first_request_input = None; turn_total = Some turn_total }
      }
    |> Masc.Keeper_official_client_finish.response ~latency_ms:10
  in
  let claude_unreported_resp = claude_turn_resp () in
  let claude_unreported_usage = Option.get claude_unreported_resp.usage in
  check int "claude accounting input stays 120 when cache is omitted" 120
    claude_unreported_usage.input_tokens;
  let claude_unreported_payload =
    (Cost_events.assemble_cost_event_payload
      ~agent_name:"keeper"
      ~task_id:None
      ~trace_id:"trace-claude"
      ~keeper_turn_id:5
      ~agent_core_turn_ordinal:0
      ~model:claude_unreported_resp.model
      ~usage_projection:(Cost_ledger.Raw_observation Runtime_usage_scope.Turn_total)
      ~input_tokens:claude_unreported_usage.input_tokens
      ~output_tokens:claude_unreported_usage.output_tokens
      ~cost_usd:None
      ?cache_creation_input_tokens:
        (Agent_core.Types.reported_cache_creation_input_tokens claude_unreported_resp)
      ?cache_read_input_tokens:
        (Agent_core.Types.reported_cache_read_input_tokens claude_unreported_resp)
      ?telemetry:claude_unreported_resp.telemetry
      ()).Cost_events.payload
  in
  check_null_field claude_unreported_payload "cache_creation_tokens";
  check_null_field claude_unreported_payload "cache_read_tokens";
  check_null_field claude_unreported_payload "cache_miss_input_tokens";
  check_null_field claude_unreported_payload "non_cached_input_tokens";
  let claude_zero_resp = claude_turn_resp ~cache_creation:0 ~cache_read:0 () in
  let claude_zero_usage = Option.get claude_zero_resp.usage in
  let claude_zero_payload =
    (Cost_events.assemble_cost_event_payload
      ~agent_name:"keeper"
      ~task_id:None
      ~trace_id:"trace-claude"
      ~keeper_turn_id:6
      ~agent_core_turn_ordinal:0
      ~model:claude_zero_resp.model
      ~usage_projection:(Cost_ledger.Raw_observation Runtime_usage_scope.Turn_total)
      ~input_tokens:claude_zero_usage.input_tokens
      ~output_tokens:claude_zero_usage.output_tokens
      ~cost_usd:None
      ?cache_creation_input_tokens:
        (Agent_core.Types.reported_cache_creation_input_tokens claude_zero_resp)
      ?cache_read_input_tokens:
        (Agent_core.Types.reported_cache_read_input_tokens claude_zero_resp)
      ?telemetry:claude_zero_resp.telemetry
      ()).Cost_events.payload
  in
  check int "claude explicit zero cache creation stays 0" 0
    (int_field claude_zero_payload "cache_creation_tokens");
  check int "claude explicit zero cache read stays 0" 0
    (int_field claude_zero_payload "cache_read_tokens");
  check int "claude explicit zero cache yields 120 miss" 120
    (int_field claude_zero_payload "cache_miss_input_tokens");
  let claude_positive_resp =
    claude_turn_resp ~cache_creation:10 ~cache_read:40 ()
  in
  let claude_positive_usage = Option.get claude_positive_resp.usage in
  check int "claude inclusive accounting input adds cache write and read" 170
    claude_positive_usage.input_tokens;
  let claude_positive_payload =
    (Cost_events.assemble_cost_event_payload
      ~agent_name:"keeper"
      ~task_id:None
      ~trace_id:"trace-claude"
      ~keeper_turn_id:7
      ~agent_core_turn_ordinal:0
      ~model:claude_positive_resp.model
      ~usage_projection:(Cost_ledger.Raw_observation Runtime_usage_scope.Turn_total)
      ~input_tokens:claude_positive_usage.input_tokens
      ~output_tokens:claude_positive_usage.output_tokens
      ~cost_usd:None
      ?cache_creation_input_tokens:
        (Agent_core.Types.reported_cache_creation_input_tokens claude_positive_resp)
      ?cache_read_input_tokens:
        (Agent_core.Types.reported_cache_read_input_tokens claude_positive_resp)
      ?telemetry:claude_positive_resp.telemetry
      ()).Cost_events.payload
  in
  check int "claude positive cache creation is 10" 10
    (int_field claude_positive_payload "cache_creation_tokens");
  check int "claude positive cache read is 40" 40
    (int_field claude_positive_payload "cache_read_tokens");
  check int "claude positive cache yields 120 miss" 120
    (int_field claude_positive_payload "cache_miss_input_tokens");
  check int "claude positive cache yields 130 non-cached" 130
    (int_field claude_positive_payload "non_cached_input_tokens")
;;

let () =
  run "cost_token_decouple"
    [
      ( "decouple",
        [
          test_case "untrusted tokens + positive cost is accounted" `Quick
            test_untrusted_tokens_positive_cost_is_accounted;
          test_case "untrusted tokens still surface usage_trust" `Quick
            test_untrusted_tokens_still_surface_trust;
        ] );
      ( "no-op-leg",
        [
          test_case "untrusted tokens + zero cost stays 0.0/untrusted" `Quick
            test_untrusted_tokens_zero_cost_stays_zero;
          test_case "reported zero cost is a reported cost" `Quick
            test_reported_zero_cost_is_reported;
          test_case "invalid cost keeps its reason" `Quick test_unrepresentable_cost_keeps_its_reason;
          test_case "invalid charge keeps its reason after serialization" `Quick
            test_invalid_charge_never_settles_a_zero;
          test_case "zero counters with failed pricing" `Quick test_zero_counters_after_pricing_failure;
          test_case "absent cost is unreported" `Quick
            test_absent_cost_is_unreported;
          test_case "cache-only usage distinguishes zero from missing cost" `Quick
            test_cache_only_usage_distinguishes_zero_from_missing_cost;
          test_case "zero tokens with reported zero is no_tokens" `Quick
            test_zero_tokens_with_reported_zero_is_no_tokens;
          test_case "trusted tokens + positive cost unchanged" `Quick
            test_trusted_tokens_positive_cost_unchanged;
        ] );
      ( "cache-delta",
        [
          test_case "response and settlement token attribution" `Quick
            test_response_and_settlement_accounting;
          test_case "trusted tokens include cache delta" `Quick
            test_trusted_tokens_include_cache_delta;
          test_case "invalid tokens retain cache delta" `Quick
            test_invalid_tokens_retain_cache_delta;
          test_case "zero and large counts are retained" `Quick
            test_zero_and_large_counts_are_retained;
          test_case "missing usage is explicit null" `Quick
            test_missing_usage_is_explicit_null;
          test_case "native decode rate uses current field only" `Quick
            test_native_decode_rate_uses_current_field_only;
          test_case "timings cache_n/prompt_n land on payload" `Quick
            test_timings_cache_fields_land_on_payload;
          test_case "a request row names its cache lifetime" `Quick
            test_a_request_row_names_its_cache_lifetime;
          test_case "upstream provider lands on request rows only and redacts in runtime json" `Quick
            test_upstream_provider_lands_on_request_rows_only;
          test_case "gateway spend lands on request rows only" `Quick
            test_gateway_spend_lands_on_request_rows_only;
          test_case "request cache fields read back as written" `Quick
            test_request_cache_fields_read_back_as_written;
          test_case "turn complete carries both cache counts" `Quick
            test_turn_complete_carries_both_cache_counts;
          test_case "unreported wire cache is null, not zero" `Quick
            test_unreported_wire_cache_is_null_not_zero;
        ] );
      ( "usage-scope",
        [
          test_case "raw rows carry their scope" `Quick test_raw_rows_carry_their_scope;
          test_case "a raw row without a scope is rejected" `Quick
            test_a_raw_row_without_a_scope_is_rejected;
          test_case "a resolved row with a scope is rejected" `Quick
            test_a_resolved_row_with_a_scope_is_rejected;
        ] );
      ( "attempt-reading",
        [
          test_case "an attempt row round-trips its reading" `Quick
            test_an_attempt_row_round_trips_its_reading;
          test_case "an attempt row without its reading is rejected" `Quick
            test_an_attempt_row_without_its_reading_is_rejected;
          test_case "attempts of two runs have distinct keys" `Quick
            test_attempts_of_two_runs_have_distinct_keys;
          test_case "an attempt row without its run is refused" `Quick
            test_an_attempt_row_without_its_run_is_refused;
          test_case "an attempt row without its runtime is refused" `Quick
            test_an_attempt_row_without_its_runtime_is_refused;
          test_case "a manual attempt row is rejected" `Quick
            test_a_manual_attempt_row_is_rejected;
          test_case "an attempt reading keys apart from the turn" `Quick
            test_an_attempt_reading_keys_apart_from_the_turn;
        ] );
    ]
