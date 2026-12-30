open Test_graphql_api_fixture

module Graphql_field_permissions = Masc.Graphql_field_permissions


module Auth_gate = Masc.Auth_gate
module Keeper_cost_view = Masc.Keeper_cost_view

(* Query.keeperCosts hands the window the server's reader answered over as
   typed fields: a sum no sample reported is null, the three sample counts stay
   apart, and a reader's refusal is the field's error. *)
let test_keeper_costs_query () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let counts reported unreported unread : Keeper_cost_view.sample_counts =
    { reported; unreported; unread }
  in
  let row ?total_input_tokens ?total_output_tokens ?cache_hit_pct ?p50_latency_ms
      ?p95_latency_ms keeper_name ~total_cost_usd ~total_tokens ~cost_samples
      ~tokens_samples ~sample_count : Keeper_cost_view.keeper_row =
    { keeper_name
    ; total_cost_usd
    ; cost_samples
    ; total_input_tokens
    ; total_output_tokens
    ; total_tokens
    ; cache_hit_pct
    ; tokens_samples
    ; p50_latency_ms
    ; p95_latency_ms
    ; sample_count
    ; metrics_read = Keeper_cost_view.Read { malformed_rows = 0; unread_turn_rows = 0 }
    }
  in
  let reader ~window_minutes : (Keeper_cost_view.t, string) result =
    Ok
      { Keeper_cost_view.keepers =
          [ row ~total_input_tokens:180 ~total_output_tokens:120
              ~cache_hit_pct:50.0 ~p50_latency_ms:110.5 ~p95_latency_ms:420.25
              "alpha" ~total_cost_usd:(Some 1.5) ~total_tokens:(Some 300)
              ~cost_samples:(counts 2 1 1) ~tokens_samples:(counts 3 1 0)
              ~sample_count:4
          ; row "beta" ~total_cost_usd:None ~total_tokens:None
              ~cost_samples:(counts 0 2 0) ~tokens_samples:(counts 0 2 0)
              ~sample_count:2
          ]
      ; window_minutes
      ; generated_at = 1790000000.5
      }
  in
  let query =
    "query Q($w: Int!) { keeperCosts(windowMinutes: $w) { windowMinutes \
     generatedAt keepers { keeperName sampleCount totalTokens totalCostUsd \
     totalInputTokens totalOutputTokens p50LatencyMs p95LatencyMs cacheHitPct \
     tokensSamples { reported unreported unread } costSamples { reported \
     unreported unread } } } }"
  in
  let variables_json = `Assoc [ ("w", `Int 60) ] in
  let errors json = json |> member "errors" |> to_list in
  let answered =
    exec_ok ~config ~reads_keeper:(Fun.const true) ~keeper_costs:reader ~variables_json query
  in
  Alcotest.(check int) "an answered read has no errors" 0
    (match answered |> member "errors" with `Null -> 0 | e -> List.length (to_list e));
  let window = answered |> member "data" |> member "keeperCosts" in
  Alcotest.(check int) "the window is the one asked for" 60
    (window |> member "windowMinutes" |> to_int);
  Alcotest.(check (float 0.0)) "generatedAt is the reader's" 1790000000.5
    (window |> member "generatedAt" |> to_float);
  let by_name name =
    List.find
      (fun r -> r |> member "keeperName" |> to_string = name)
      (window |> member "keepers" |> to_list)
  in
  let counts_of r field =
    let c = r |> member field in
    ( c |> member "reported" |> to_int
    , c |> member "unreported" |> to_int
    , c |> member "unread" |> to_int )
  in
  let triple = Alcotest.(triple int int int) in
  let alpha = by_name "alpha" and beta = by_name "beta" in
  Alcotest.(check (float 0.0)) "a reported cost sum" 1.5
    (alpha |> member "totalCostUsd" |> to_float);
  Alcotest.(check int) "a reported token sum" 300
    (alpha |> member "totalTokens" |> to_int);
  Alcotest.(check int) "a reported input token sum" 180
    (alpha |> member "totalInputTokens" |> to_int);
  Alcotest.(check int) "a reported output token sum" 120
    (alpha |> member "totalOutputTokens" |> to_int);
  Alcotest.(check (float 0.0)) "a reported p50 latency" 110.5
    (alpha |> member "p50LatencyMs" |> to_float);
  Alcotest.(check (float 0.0)) "a reported p95 latency" 420.25
    (alpha |> member "p95LatencyMs" |> to_float);
  Alcotest.(check (float 0.0)) "a reported cache hit pct" 50.0
    (alpha |> member "cacheHitPct" |> to_float);
  Alcotest.(check int) "sample count" 4 (alpha |> member "sampleCount" |> to_int);
  Alcotest.check triple "cost samples keep reported, null and unread apart"
    (2, 1, 1) (counts_of alpha "costSamples");
  Alcotest.check triple "token samples keep reported, null and unread apart"
    (3, 1, 0) (counts_of alpha "tokensSamples");
  Alcotest.(check bool) "a cost no sample reported is null, not 0" true
    (beta |> member "totalCostUsd" = `Null);
  Alcotest.(check bool) "a token sum no sample reported is null, not 0" true
    (beta |> member "totalTokens" = `Null);
  List.iter
    (fun field ->
      Alcotest.(check bool)
        (field ^ " no sample reported is null, not 0")
        true (beta |> member field = `Null))
    [ "totalInputTokens"
    ; "totalOutputTokens"
    ; "p50LatencyMs"
    ; "p95LatencyMs"
    ; "cacheHitPct"
    ];
  Alcotest.check triple "a row of nulls counts them as unreported" (0, 2, 0)
    (counts_of beta "costSamples");
  let refusal = "window must be a whole number of minutes from 1 to 1440, got 0" in
  let refused =
    exec_ok ~config ~reads_keeper:(Fun.const true)
      ~keeper_costs:(fun ~window_minutes:_ -> Error refusal)
      ~variables_json:(`Assoc [ ("w", `Int 0) ]) query
  in
  Alcotest.(check bool) "the reader's refusal is the field's error" true
    (List.exists
       (fun e -> to_string_option (member "message" e) = Some refusal)
       (errors refused))

(* Query.keeperCosts filters per-Keeper rows through reads_keeper for both
   Workers and Admins (e.g. an Admin who cannot read another user's unshared
   Person Keeper). *)
let test_keeper_costs_filters_by_reads_keeper () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let counts : Keeper_cost_view.sample_counts = { reported = 1; unreported = 0; unread = 0 } in
  let row keeper_name cost : Keeper_cost_view.keeper_row =
    { keeper_name
    ; total_cost_usd = Some cost
    ; cost_samples = counts
    ; total_input_tokens = Some 100
    ; total_output_tokens = Some 50
    ; total_tokens = Some 150
    ; cache_hit_pct = None
    ; tokens_samples = counts
    ; p50_latency_ms = None
    ; p95_latency_ms = None
    ; sample_count = 1
    ; metrics_read = Keeper_cost_view.Read { malformed_rows = 0; unread_turn_rows = 0 }
    }
  in
  let reader ~window_minutes : (Keeper_cost_view.t, string) result =
    Ok
      { Keeper_cost_view.keepers = [ row "alpha" 1.0; row "beta" 2.5 ]
      ; window_minutes
      ; generated_at = 1790000000.5
      }
  in
  let query = "{ keeperCosts(windowMinutes: 60) { keepers { keeperName } } }" in
  let names_for ~caller ~reads_keeper =
    let answered = exec_ok ~config ~caller ~reads_keeper ~keeper_costs:reader query in
    Alcotest.(check bool) "no errors" true (answered |> member "errors" = `Null);
    answered |> member "data" |> member "keeperCosts" |> member "keepers" |> to_list
    |> List.map (fun r -> r |> member "keeperName" |> to_string)
  in
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  Alcotest.(check (list string)) "worker sees only admitted keeper" [ "alpha" ]
    (names_for ~caller:worker ~reads_keeper:(String.equal "alpha"));
  Alcotest.(check (list string)) "admin also respects reads_keeper" [ "alpha" ]
    (names_for ~caller:admin ~reads_keeper:(String.equal "alpha"));
  Alcotest.(check (list string)) "reads_keeper denying all returns empty list" []
    (names_for ~caller:worker ~reads_keeper:(Fun.const false))

(* Query.keeperEfficiency filters keepers, fleet totals, and daysCovered through
   reads_keeper so hidden Keepers do not leak into fleet averages. *)
let test_keeper_efficiency_filters_by_reads_keeper () =
  with_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let ts = Unix.gettimeofday () in
  let tm = Unix.gmtime ts in
  let timestamp =
    Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02dZ"
      (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) tm.Unix.tm_mday
      tm.Unix.tm_hour tm.Unix.tm_min tm.Unix.tm_sec
  in
  let row usage_projection ~agent ~turn ~cost_usd =
    Cost_ledger.to_json
      { Cost_ledger.agent
      ; task_id = None
      ; model = "eff_fixture"
      ; usage = Cost_ledger.Usage_reported { input_tokens = 100; output_tokens = 50; cost_usd }
      ; usage_projection
      ; timestamp
      ; ts_unix = ts
      ; source =
          Cost_ledger.Auto_trajectory
            { trace_id = "trace-eff-" ^ agent
            ; keeper_turn_id = turn
            ; agent_core_turn_ordinal = 0
            }
      }
  in
  let resolved_row = row Cost_ledger.Resolved_delta in
  let store = Cost_ledger.store_of_base_path ~base_path in
  Fun.protect
    ~finally:(fun () -> Dated_jsonl.close store)
    (fun () ->
      Dated_jsonl.append_at store ~ts (row (Cost_ledger.Raw_observation Runtime_usage_scope.Per_request)
        ~agent:"pending" ~turn:1 ~cost_usd:2.5);
      Dated_jsonl.append_at store ~ts (resolved_row ~agent:"alpha" ~turn:1 ~cost_usd:0.5);
      Dated_jsonl.append_at store ~ts (resolved_row ~agent:"beta" ~turn:1 ~cost_usd:4.5);
      Dated_jsonl.append_at store ~ts (resolved_row ~agent:"beta" ~turn:2 ~cost_usd:5.5));
  let tools = Dated_jsonl.open_store
      Dated_jsonl.Store.(at (root_of_masc_dir (Common.masc_dir_from_base_path ~base_path)) Root.Tool_calls) in
  let append_tool keeper fields =
    Dated_jsonl.append_at tools ~ts
      (`Assoc ([ "keeper", `String keeper; "record_kind", `String "tool_call"
               ; "tool", `String "Execute"; "disposition", `String "completed" ] @ fields))
  in
  Fun.protect ~finally:(fun () -> Dated_jsonl.close tools) (fun () ->
    append_tool "alpha" [ "duration_ms", `Float 0. ];
    append_tool "alpha" [];
    append_tool "alpha" [ "duration_ms", `Int (-1) ];
    Dated_jsonl.append_at tools ~ts
      (`Assoc ["keeper", `String "beta"; "record_kind", `String "unrecognized"]));
  let query =
    "{ keeperEfficiency { daysCovered toolRowsRejected costRowsDecoded costRowsConflicting costRowsRejected costRowsUnattributed \
     costFieldsComplete fleet { turnsTotal costComplete rates { costUsdPerTurn callsPerTurn \
     toolSPerTurn inputTokensPerTurn outputTokensPerTurn } } \
     keepers { keeper turns costUsd costSubtotalUsd costComplete rawOnlyTurns manualRows inputTokensComplete outputTokensComplete failed unsettled malformed \
     toolTiming { rowsComplete measured missing invalid overflowed subtotalMs totalMs } } } }"
  in
  let run ~caller ~reads_keeper =
    let answered = exec_ok ~config ~caller ~reads_keeper query in
    Alcotest.(check bool) "no errors" true (answered |> member "errors" = `Null);
    answered |> member "data" |> member "keeperEfficiency"
  in
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let full = run ~caller:admin ~reads_keeper:(Fun.const true) in
  Alcotest.(check int) "full reader sees tool damage" 1
    (full |> member "toolRowsRejected" |> to_int);
  Alcotest.(check bool) "damaged tool rows prevent complete call rate" true
    ((full |> member "fleet" |> member "rates" |> member "callsPerTurn") = `Null);
  let pending = run ~caller:worker ~reads_keeper:(String.equal "pending") in
  let row = pending |> member "keepers" |> index 0 in
  Alcotest.(check bool) "a raw-only price has no subtotal" true
    (List.assoc_opt "costSubtotalUsd" (to_assoc row) = Some `Null);
  Alcotest.(check int) "automatic reading is linked" 0 (row |> member "manualRows" |> to_int);
  Alcotest.(check int) "raw turn is visible" 1 (row |> member "rawOnlyTurns" |> to_int);
  List.iter (fun key -> Alcotest.(check bool) "no settlement coverage" false (member key row |> to_bool))
    ["costComplete"; "inputTokensComplete"; "outputTokensComplete"];
  let rates = pending |> member "fleet" |> member "rates" in
  List.iter (fun key -> Alcotest.(check bool) "no rate without settlement" true
    (List.assoc_opt key (to_assoc rates) = Some `Null))
    ["inputTokensPerTurn"; "outputTokensPerTurn"; "costUsdPerTurn"];
  Alcotest.(check int) "full fleet turnsTotal" 4
    (full |> member "fleet" |> member "turnsTotal" |> to_int);
  List.iter
    (fun (label, caller) ->
      let scoped = run ~caller ~reads_keeper:(String.equal "alpha") in
      Alcotest.(check int) (label ^ " no hidden tool damage") 0
        (scoped |> member "toolRowsRejected" |> to_int);
      let duration = scoped |> member "keepers" |> index 0 |> member "toolTiming" in
      Alcotest.(check (list int)) "timing measurements" [1;1;1]
        (List.map (fun key -> duration |> member key |> to_int) ["measured"; "missing"; "invalid"]);
      Alcotest.(check (float 0.)) "reported zero subtotal" 0.
        (duration |> member "subtotalMs" |> to_float);
      Alcotest.(check bool) "incomplete time and per-turn time stay null" true
        (member "totalMs" duration = `Null && (scoped |> member "fleet" |> member "rates" |> member "toolSPerTurn") = `Null);
      Alcotest.(check (float 0.)) "intact scoped calls per turn" 3.
        (scoped |> member "fleet" |> member "rates" |> member "callsPerTurn" |> to_float);
      Alcotest.(check int) (label ^ ": source count scoped") 1
        (scoped |> member "costRowsDecoded" |> to_int);
      Alcotest.(check int) (label ^ ": daysCovered") 1
        (scoped |> member "daysCovered" |> to_int);
      Alcotest.(check (list string)) (label ^ ": only alpha") [ "alpha" ]
        (scoped |> member "keepers" |> to_list
         |> List.map (fun r -> r |> member "keeper" |> to_string));
      Alcotest.(check int) (label ^ ": fleet turnsTotal") 1
        (scoped |> member "fleet" |> member "turnsTotal" |> to_int);
      Alcotest.(check (float 1e-9)) (label ^ ": fleet costUsdPerTurn") 0.5
        (scoped |> member "fleet" |> member "rates" |> member "costUsdPerTurn" |> to_float))
    [ ("worker", worker); ("admin with narrow reads_keeper", admin) ];
  let none = run ~caller:worker ~reads_keeper:(Fun.const false) in
  Alcotest.(check int) "denied all: daysCovered is 0" 0
    (none |> member "daysCovered" |> to_int);
  Alcotest.(check int) "denied all: fleet turnsTotal is 0" 0
    (none |> member "fleet" |> member "turnsTotal" |> to_int);
  Alcotest.(check bool) "no rate for a zero denominator" true
    ((none |> member "fleet" |> member "rates" |> member "costUsdPerTurn") = `Null);
  let strict query =
    let response = Masc_test_graphql.handle_query ~config ~caller:admin
        ~reads_keeper:(String.equal "alpha") ~query () in
    Yojson.Safe.from_string response.body
  in
  let common = strict
      "{ keeperEfficiency { month fleet { turnsTotal } keepers { keeper turns calls } } }" in
  let visible = common |> member "data" |> member "keeperEfficiency" |> member "keepers" in
  Alcotest.(check int) "common query keeps all scoped calls" 3
    (visible |> index 0 |> member "calls" |> to_int);
  List.iter
    (fun query ->
      let response = strict query in
      Alcotest.(check bool) "a required measurement fails explicitly" true
        (response |> member "errors" |> to_list <> []);
      Alcotest.(check bool) "a required measurement can invalidate the entire response" true
        (member "data" response = `Null))
    [ "{ keeperEfficiency { month keepers { keeper calls toolMs } } }"
    ; "{ keeperEfficiency { keepers { keeper calls } fleet { turnsTotal toolSPerTurn } } }"
    ];
  let intact = strict
      "{ keeperEfficiency { fleet { callsPerTurn costUsdPerTurn inputTokensPerTurn outputTokensPerTurn } } }" in
  let observed = intact |> member "data" |> member "keeperEfficiency" |> member "fleet" in
  Alcotest.(check (list (float 1e-9))) "intact required rates" [3.; 0.5; 100.; 50.]
    (List.map (fun key -> member key observed |> to_float)
       ["callsPerTurn"; "costUsdPerTurn"; "inputTokensPerTurn"; "outputTokensPerTurn"]);
  let more = Cost_ledger.store_of_base_path ~base_path in
  Fun.protect ~finally:(fun () -> Dated_jsonl.close more) (fun () ->
    Dated_jsonl.append_at more ~ts (resolved_row ~agent:"pending" ~turn:2 ~cost_usd:0.75));
  let mixed = run ~caller:worker ~reads_keeper:(String.equal "pending") in
  let partial = mixed |> member "keepers" |> index 0 in
  Alcotest.(check (float 0.)) "partial price is measurable" 0.75
    (member "costSubtotalUsd" partial |> to_float);
  Alcotest.(check bool) "the amount is marked incomplete" false
    (member "costComplete" partial |> to_bool);
  Alcotest.(check bool) "no price per turn for the mixed month" true
    ((mixed |> member "fleet" |> member "rates" |> member "costUsdPerTurn") = `Null);
  Alcotest.(check int) "denied all: keepers empty" 0
    (none |> member "keepers" |> to_list |> List.length);
  let more = Cost_ledger.store_of_base_path ~base_path in
  Fun.protect ~finally:(fun () -> Dated_jsonl.close more) (fun () ->
    Dated_jsonl.append_at more ~ts (resolved_row ~agent:"beta" ~turn:1 ~cost_usd:12.0));
  let alpha = run ~caller:worker ~reads_keeper:(String.equal "alpha") in
  Alcotest.(check int) "hidden conflict does not change the visible report" 0
    (alpha |> member "costRowsConflicting" |> to_int);
  let beta = run ~caller:worker ~reads_keeper:(String.equal "beta") in
  Alcotest.(check int) "both claims are excluded" 2
    (beta |> member "costRowsConflicting" |> to_int);
  Alcotest.(check int) "the three rows all decoded" 3
    (beta |> member "costRowsDecoded" |> to_int);
  Alcotest.(check (float 0.)) "only the unrelated turn contributes" 5.5
    (beta |> member "keepers" |> index 0 |> member "costUsd" |> to_float);
  Alcotest.(check bool) "no monthly spend rate after collision" true
    ((beta |> member "fleet" |> member "rates" |> member "costUsdPerTurn") = `Null)

(* Query.keeperGatewaySpend answers a ledger with no rows as an empty window,
   and refuses a window that is not from one day up to the days the ledger
   keeps. The sums themselves are read by [Keeper_efficiency] and tested there. *)
let test_keeper_gateway_spend_query () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let query =
    "query Q($d: Int!) { keeperGatewaySpend(days: $d) { firstDay lastDay \
     daysWithRows rows { keeperName billingSource requests \
     requestsWithAllowance allowanceUsd } } }"
  in
  let errors json =
    match json |> member "errors" with `Null -> [] | e -> to_list e
  in
  let run days =
    exec_ok ~config ~reads_keeper:(Fun.const true)
      ~variables_json:(`Assoc [ ("d", `Int days) ]) query
  in
  let answered = run 1 in
  Alcotest.(check int) "an empty ledger is not an error" 0
    (List.length (errors answered));
  let window = answered |> member "data" |> member "keeperGatewaySpend" in
  Alcotest.(check int) "no day carries a row" 0
    (window |> member "daysWithRows" |> to_int);
  Alcotest.(check int) "no row" 0
    (window |> member "rows" |> to_list |> List.length);
  Alcotest.(check string) "a one-day window starts and ends on one day"
    (window |> member "firstDay" |> to_string)
    (window |> member "lastDay" |> to_string);
  List.iter
    (fun days ->
      Alcotest.(check bool)
        (Printf.sprintf "%d days is refused" days)
        true
        (List.length (errors (run days)) >= 1))
    [ 0; -1; 1_000_000 ]

(* A request's gateway spend reaches the five fields of its row. A swap of
   [requests] and [requestsWithAllowance], or of the label and the Keeper, would
   draw a line that looks right and is wrong. The window is two days so a row
   written just after UTC midnight is still inside it. *)
let test_keeper_gateway_spend_rows_reach_their_fields () =
  with_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let ts = Unix.gettimeofday () -. 30.0 in
  let tm = Unix.gmtime ts in
  let timestamp =
    Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02dZ"
      (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) tm.Unix.tm_mday
      tm.Unix.tm_hour tm.Unix.tm_min tm.Unix.tm_sec
  in
  let request_row ~turn gateway =
    Cost_ledger.to_json
      ~extra_fields:(Gateway_spend_fields.to_fields (Some gateway))
      { Cost_ledger.agent = "keeper-gql-gs"
      ; task_id = None
      ; model = "gateway_fixture"
      ; usage =
          Cost_ledger.Usage_reported
            { input_tokens = 10; output_tokens = 5; cost_usd = 0.0 }
      ; usage_projection =
          Cost_ledger.Raw_observation Runtime_usage_scope.Per_request
      ; timestamp
      ; ts_unix = ts
      ; source =
          Cost_ledger.Auto_trajectory
            { trace_id = "trace-gql-gs"
            ; keeper_turn_id = turn
            ; agent_core_turn_ordinal = 0
            }
      }
  in
  let store = Cost_ledger.store_of_base_path ~base_path in
  Fun.protect
    ~finally:(fun () -> Dated_jsonl.close store)
    (fun () ->
      Dated_jsonl.append_at store ~ts
        (request_row ~turn:1
           { Gateway_spend_fields.billing_source = Some "go-plus"
           ; list_cost_usd = Some 0.2
           ; allowance_usd = Some 0.25
           });
      Dated_jsonl.append_at store ~ts
        (request_row ~turn:2
           { Gateway_spend_fields.billing_source = Some "go-plus"
           ; list_cost_usd = Some 0.1
           ; allowance_usd = None
           }));
  let answered =
    exec_ok ~config ~reads_keeper:(Fun.const true)
      "{ keeperGatewaySpend(days: 2) { daysWithRows rows { keeperName \
       billingSource requests requestsWithAllowance allowanceUsd } } }"
  in
  Alcotest.(check bool) "no errors" true
    (match answered |> member "errors" with `Null -> true | _ -> false);
  let window = answered |> member "data" |> member "keeperGatewaySpend" in
  Alcotest.(check int) "one day carries a row" 1
    (window |> member "daysWithRows" |> to_int);
  match window |> member "rows" |> to_list with
  | [ row ] ->
      Alcotest.(check string) "keeper" "keeper-gql-gs"
        (row |> member "keeperName" |> to_string);
      Alcotest.(check string) "label as the gateway wrote it" "go-plus"
        (row |> member "billingSource" |> to_string);
      Alcotest.(check int) "requests" 2 (row |> member "requests" |> to_int);
      Alcotest.(check int) "requests that carried an allowance" 1
        (row |> member "requestsWithAllowance" |> to_int);
      Alcotest.(check (float 1e-9)) "allowance" 0.25
        (row |> member "allowanceUsd" |> to_float)
  | rows ->
      Alcotest.failf "expected one row, got %d" (List.length rows)

(* Query.keeperGatewaySpend filters rows and daysWithRows by reads_keeper so
   hidden Keepers never appear or inflate daysWithRows. *)
let test_keeper_gateway_spend_filters_by_reads_keeper () =
  with_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let now = Unix.gettimeofday () -. 30.0 in
  let yesterday = now -. 86_400.0 in
  let row_at ~ts ~agent ~turn ~billing_source ~allowance_usd =
    let tm = Unix.gmtime ts in
    let timestamp =
      Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02dZ"
        (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) tm.Unix.tm_mday
        tm.Unix.tm_hour tm.Unix.tm_min tm.Unix.tm_sec
    in
    Cost_ledger.to_json
      ~extra_fields:
        (Gateway_spend_fields.to_fields
           (Some
              { Gateway_spend_fields.billing_source = Some billing_source
              ; list_cost_usd = Some 0.1
              ; allowance_usd = Some allowance_usd
              }))
      { Cost_ledger.agent
      ; task_id = None
      ; model = "gateway_fixture"
      ; usage = Cost_ledger.Usage_reported { input_tokens = 10; output_tokens = 5; cost_usd = 0.0 }
      ; usage_projection = Cost_ledger.Raw_observation Runtime_usage_scope.Per_request
      ; timestamp
      ; ts_unix = ts
      ; source =
          Cost_ledger.Auto_trajectory
            { trace_id = "trace-gs-" ^ agent
            ; keeper_turn_id = turn
            ; agent_core_turn_ordinal = 0
            }
      }
  in
  let store = Cost_ledger.store_of_base_path ~base_path in
  Fun.protect
    ~finally:(fun () -> Dated_jsonl.close store)
    (fun () ->
      Dated_jsonl.append_at store ~ts:now
        (row_at ~ts:now ~agent:"alpha" ~turn:1 ~billing_source:"go-plus" ~allowance_usd:0.25);
      Dated_jsonl.append_at store ~ts:yesterday
        (row_at ~ts:yesterday ~agent:"beta" ~turn:1 ~billing_source:"go" ~allowance_usd:0.5));
  (* Use 3 days so both [now] (30s ago) and [yesterday] stay inside the UTC
     window even right after UTC midnight. *)
  let query = "{ keeperGatewaySpend(days: 3) { daysWithRows rows { keeperName } } }" in
  let run ~caller ~reads_keeper =
    let answered = exec_ok ~config ~caller ~reads_keeper query in
    Alcotest.(check bool) "no errors" true (answered |> member "errors" = `Null);
    answered |> member "data" |> member "keeperGatewaySpend"
  in
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let full = run ~caller:admin ~reads_keeper:(Fun.const true) in
  Alcotest.(check int) "full daysWithRows" 2 (full |> member "daysWithRows" |> to_int);
  List.iter
    (fun (label, caller) ->
      let scoped = run ~caller ~reads_keeper:(String.equal "alpha") in
      Alcotest.(check int) (label ^ ": daysWithRows excludes hidden-only day") 1
        (scoped |> member "daysWithRows" |> to_int);
      Alcotest.(check (list string)) (label ^ ": rows only contain alpha") [ "alpha" ]
        (scoped |> member "rows" |> to_list
         |> List.map (fun r -> r |> member "keeperName" |> to_string)))
    [ ("worker", worker); ("admin with narrow reads_keeper", admin) ];
  let none = run ~caller:worker ~reads_keeper:(Fun.const false) in
  Alcotest.(check int) "denied all: daysWithRows is 0" 0
    (none |> member "daysWithRows" |> to_int);
  Alcotest.(check int) "denied all: rows empty" 0
    (none |> member "rows" |> to_list |> List.length)

(* Query.toolSeries hands the chart the buckets, totals and failure classes of
   Tool_metrics_series. The width is an enum, [sinceHours] left out is 24,
   [utcOffsetMin] and [toolName] reach the reader as written (inline or as
   variables, or None when omitted). A reader's refusal, an unknown width, and
   a caller without CanReadState each end in an error, and the last two never
   reach the reader. *)
let test_tool_series_query () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let ok = function
    | Ok v -> v
    | Error e -> Alcotest.failf "series setup: %s" e
  in
  let hour = 3600.0 in
  let until = 1_790_002_800.0 in
  let since = until -. (3.0 *. hour) in
  let series =
    let builder =
      Tool_metrics_series.builder
        (ok
           (Tool_metrics_series.window ~since ~until
              ~width:Tool_metrics_series.Hour ~utc_offset_min:0))
    in
    let sample ?(tool_name = "tool_execute") ?failure_class ts disposition
        duration_ms : Tool_metrics_series.sample =
      { ts
      ; tool_name
      ; disposition
      ; duration_ms
      ; result_bytes = None
      ; failure_class
      ; caller = None
      }
    in
    List.iter
      (fun s -> ok (Tool_metrics_series.add builder s))
      [ sample (since +. 10.0) Tool_metrics_series.Completed 100.0
      ; sample ~failure_class:Tool_result.Runtime_failure (since +. 20.0)
          Tool_metrics_series.Failed 300.0
      ; sample (since +. 30.0) Tool_metrics_series.Completed 200.0
      ; sample ~tool_name:"tool_read" (since +. hour +. 5.0)
          Tool_metrics_series.Deferred 50.0
      ; sample ~tool_name:"tool_read" (since +. hour +. 15.0)
          Tool_metrics_series.Failed 50.0
      ];
    Tool_metrics_series.finish builder
  in
  let asked = ref [] in
  let reader ~since_hours ~width ?utc_offset_min ?tool_name () =
    asked := ((since_hours, width), (utc_offset_min, tool_name)) :: !asked;
    Ok series
  in
  let errors json =
    match json |> member "errors" with `Null -> [] | e -> to_list e
  in
  let messages json =
    List.filter_map (fun e -> to_string_option (member "message" e)) (errors json)
  in
  let width_pp fmt = function
    | Tool_metrics_series.Hour -> Format.pp_print_string fmt "Hour"
    | Tool_metrics_series.Day -> Format.pp_print_string fmt "Day"
  in
  let asked_t =
    Alcotest.(
      list
        (pair
           (pair (float 0.0) (testable width_pp ( = )))
           (pair (option int) (option string))))
  in
  let answered =
    exec_ok ~config ~tool_series:reader
      "{ toolSeries(bucket: HOUR) { generatedAt windowSince total { callCount \
       failureCount failureClasses { dependencyUnavailable policyRejection \
       runtimeFailure workflowRejection operatorCancelled } \
       failureUnclassifiedCount deferredCount totalMs p50Ms p95Ms maxMs } \
       buckets { start callCount failureCount deferredCount p95Ms } } }"
  in
  Alcotest.(check int) "an answered read has no errors" 0
    (List.length (errors answered));
  Alcotest.check asked_t "a span left out is 24 hours, offset and tool are None"
    [ ((24.0, Tool_metrics_series.Hour), (None, None)) ] !asked;
  let read = answered |> member "data" |> member "toolSeries" in
  Alcotest.(check (float 0.0)) "generatedAt is the end of the window" until
    (read |> member "generatedAt" |> to_float);
  Alcotest.(check (float 0.0)) "windowSince is the start of the window" since
    (read |> member "windowSince" |> to_float);
  let total = read |> member "total" in
  Alcotest.(check (list int)) "total counts" [ 5; 2; 1; 1 ]
    [ total |> member "callCount" |> to_int
    ; total |> member "failureCount" |> to_int
    ; total |> member "failureUnclassifiedCount" |> to_int
    ; total |> member "deferredCount" |> to_int
    ];
  Alcotest.(check (list int)) "total failureClasses" [ 0; 0; 1; 0; 0 ]
    (List.map
       (fun k -> total |> member "failureClasses" |> member k |> to_int)
       [ "dependencyUnavailable"
       ; "policyRejection"
       ; "runtimeFailure"
       ; "workflowRejection"
       ; "operatorCancelled"
       ]);
  Alcotest.(check (float 0.0)) "total totalMs" 700.0
    (total |> member "totalMs" |> to_float);
  Alcotest.(check (list (option (float 0.0)))) "total percentiles and max"
    [ Some 100.0; Some 300.0; Some 300.0 ]
    (List.map
       (fun k -> to_float_option (total |> member k))
       [ "p50Ms"; "p95Ms"; "maxMs" ]);
  let buckets = read |> member "buckets" |> to_list in
  Alcotest.(check (list (float 0.0))) "one bucket per hour, oldest first"
    [ since; since +. hour; since +. (2.0 *. hour) ]
    (List.map (fun b -> b |> member "start" |> to_float) buckets);
  let counts b =
    List.map
      (fun k -> b |> member k |> to_int)
      [ "callCount"; "failureCount"; "deferredCount" ]
  in
  Alcotest.(check (list (list int))) "the counts of each bucket"
    [ [ 3; 1; 0 ]; [ 2; 1; 1 ]; [ 0; 0; 0 ] ]
    (List.map counts buckets);
  (* The three durations 100, 200 and 300 ms give a p50 of 200 and a p95 of
     300, so a field read from the wrong percentile shows. *)
  Alcotest.(check (list (option (float 0.0)))) "a bucket where nothing ran has no p95"
    [ Some 300.0; Some 50.0; None ]
    (List.map (fun b -> to_float_option (b |> member "p95Ms")) buckets);
  asked := [];
  ignore
    (exec_ok ~config ~tool_series:reader
       "{ toolSeries(bucket: DAY, sinceHours: 48, utcOffsetMin: 540, toolName: \
        \"Execute\") { generatedAt } }");
  Alcotest.check asked_t "inline span, width, offset and tool reach the reader"
    [ ((48.0, Tool_metrics_series.Day), (Some 540, Some "Execute")) ] !asked;
  asked := [];
  let by_variable =
    exec_ok ~config ~tool_series:reader
      ~variables_json:
        (`Assoc
          [ ("b", `String "DAY")
          ; ("h", `Int 6)
          ; ("o", `Int (-300))
          ; ("t", `String "tool_execute")
          ])
      "query Q($b: ToolSeriesWidth!, $h: Int, $o: Int, $t: String) { \
       toolSeries(bucket: $b, sinceHours: $h, utcOffsetMin: $o, toolName: $t) \
       { generatedAt } }"
  in
  Alcotest.(check int) "variables answer" 0 (List.length (errors by_variable));
  Alcotest.check asked_t "variables reach the reader"
    [ ((6.0, Tool_metrics_series.Day), (Some (-300), Some "tool_execute")) ]
    !asked;
  let refusal = "window is longer than 31 days" in
  Alcotest.(check (list string)) "the reader's refusal is the field's error"
    [ refusal ]
    (messages
       (exec_ok ~config
          ~tool_series:(fun ~since_hours:_ ~width:_ ?utc_offset_min:_ ?tool_name:_ () ->
            Error refusal)
          "{ toolSeries(bucket: HOUR, sinceHours: 99999) { generatedAt } }"));
  (* The width is an enum, so a value outside it is refused before or during
     execution, whichever stage the schema checks enum literals at. *)
  asked := [];
  let unknown_width =
    Masc_test_graphql.handle_query ~config
      ~caller:(Masc_test_deps.operator_caller ()) ~tool_series:reader
      ~query:"{ toolSeries(bucket: WEEK) { generatedAt } }" ()
  in
  Alcotest.(check bool) "a width that is not an enum value is refused" true
    (match unknown_width.status with
     | `Bad_request -> true
     | `OK ->
         List.length (errors (Yojson.Safe.from_string unknown_width.body)) >= 1);
  Alcotest.check asked_t "and never reaches the reader" [] !asked;
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let player = { worker with Auth_gate.role = Masc_domain.Player } in
  let ps_id =
    id_or_fail "ps_id" (Authz_types.Permission_set_id.of_string "ps-no-read-state")
  in
  let narrowed =
    make_worker_caller
      ~narrowing:
        (Auth.Narrowed_by
           { permission_set_id = ps_id
           ; name = "tasks-write-only"
           ; permissions =
               Authz_permission_set_event.Permissions.of_list
                 [ Masc_domain.CanAddTask ]
           })
      ()
  in
  asked := [];
  List.iter
    (fun (label, caller) ->
      let denied =
        exec_ok ~config ~caller ~tool_series:reader
          "{ toolSeries(bucket: HOUR) { generatedAt } }"
      in
      Alcotest.(check bool) (label ^ " is refused") true
        (List.length (errors denied) >= 1);
      Alcotest.check asked_t (label ^ " never reaches the reader") [] !asked)
    [ ("a player", player); ("a worker narrowed away from CanReadState", narrowed) ]

(* Query.gateToolEvents: an absent window is one hour, a window outside
   [5, 1440] is clamped to it, and the approval queue is a union whose
   readable member carries the depth. *)
let test_gate_tool_events_query () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  Alcotest.(check bool)
    "field_permissions declares Query.gateToolEvents as CanReadState" true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query" && field = "gateToolEvents"
         && perm = Graphql_field_permissions.Holds Masc_domain.CanReadState)
       Graphql_field_permissions.field_permissions);
  let window_minutes ?variables_json () =
    exec_ok ~config ~reads_keeper:(Fun.const true) ?variables_json
      "query Window($w: Int) { gateToolEvents(windowMinutes: $w) { \
       windowMinutes } }"
    |> member "data" |> member "gateToolEvents" |> member "windowMinutes"
    |> to_int
  in
  let with_window w = `Assoc [ ("w", `Int w) ] in
  Alcotest.(check int) "an absent window is one hour" 60 (window_minutes ());
  Alcotest.(check int)
    "a window below the floor is clamped to it" 5
    (window_minutes ~variables_json:(with_window 1) ());
  Alcotest.(check int)
    "a window above the ceiling is clamped to it" 1440
    (window_minutes ~variables_json:(with_window 99999) ());
  Alcotest.(check int)
    "a window in range is kept" 180
    (window_minutes ~variables_json:(with_window 180) ());
  let queue =
    exec_ok ~config ~reads_keeper:(Fun.const true)
      "{ gateToolEvents { approvalQueue { __typename ... on GateApprovalQueue \
       { depth } } } }"
    |> member "data" |> member "gateToolEvents" |> member "approvalQueue"
  in
  Alcotest.(check string)
    "a readable queue is the GateApprovalQueue member" "GateApprovalQueue"
    (queue |> member "__typename" |> to_string);
  Alcotest.(check int)
    "a fresh workspace has no pending approval" 0
    (queue |> member "depth" |> to_int)

(* Query.gateToolEvents filters pending approvals and attributed rejections by
   reads_keeper, hides unattributed rejections from non-admin callers, and
   redacts GateApprovalQueueUnavailable.operatorDetail for non-admin callers. *)
let test_gate_tool_events_filters_and_redacts_operator_detail () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  Masc.Keeper_approval_queue.For_testing.reset_runtime_state ();
  Masc.Keeper_gate_tool_events.reset_for_testing ();
  Fun.protect
    ~finally:(fun () ->
      Masc.Keeper_approval_queue.For_testing.reset_runtime_state ();
      Masc.Keeper_gate_tool_events.reset_for_testing ())
    (fun () ->
      (match Masc.Keeper_approval_queue.install_persistence ~base_path with
       | Ok _ -> ()
       | Error err ->
           Alcotest.fail
             (Masc.Keeper_approval_queue_result.install_error_to_string err));
      List.iter
        (fun keeper_name ->
          match
            Masc.Keeper_approval_queue.submit_pending
              ~origin:Keeper_approval_origin.unavailable
              ~keeper_name ~tool_name:"masc_deploy" ~call_summary:None
              ~input:(`Assoc [ ("k", `String keeper_name) ]) ~base_path ()
          with
          | Ok _ -> ()
          | Error err ->
              Alcotest.fail
                (Masc.Keeper_approval_queue_result.storage_error_to_string err))
        [ "alpha"; "beta" ];
      let record = Masc.Keeper_keepalive_signal.record_tool_skipped in
      record ~base_path ~keeper_name:(Some "alpha") ~tool_name:"tool_a" ~reason_code:"denied";
      record ~base_path ~keeper_name:(Some "beta") ~tool_name:"tool_b" ~reason_code:"denied";
      record ~base_path ~keeper_name:None ~tool_name:"tool_unattr" ~reason_code:"policy";
      let elsewhere = Filename.concat base_path "elsewhere" in
      record ~base_path:elsewhere ~keeper_name:(Some "alpha") ~tool_name:"other_alpha" ~reason_code:"denied";
      record ~base_path:elsewhere ~keeper_name:None ~tool_name:"other_operator" ~reason_code:"policy";
      let query =
        "{ gateToolEvents { toolRejections { tool reason count } \
         approvalQueue { __typename \
           ... on GateApprovalQueue { depth } \
           ... on GateApprovalQueueUnavailable { title operatorDetail } } } }"
      in
      let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
      let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
      let admin_pat =
        let pat_binding =
          Authz_types.Pat_binding.Pat
            { Authz_types.Pat_scope.scope = Authz_local_operator.mcp_pat_scope
            ; expires_at = None
            }
        in
        Masc_test_deps.gate_caller ~role:Masc_domain.Admin ~pat_binding "test-admin-pat"
      in
      let read ~caller ~reads_keeper =
        let answered = exec_ok ~config ~caller ~reads_keeper query in
        Alcotest.(check bool) "no GraphQL errors" true (answered |> member "errors" = `Null);
        answered |> member "data" |> member "gateToolEvents"
      in
      let tools_of ev =
        ev |> member "toolRejections" |> to_list
        |> List.map (fun r -> r |> member "tool" |> to_string)
        |> List.sort String.compare
      in
      let admin_ev = read ~caller:admin ~reads_keeper:(String.equal "alpha") in
      Alcotest.(check int) "admin scoped depth counts only alpha" 1
        (admin_ev |> member "approvalQueue" |> member "depth" |> to_int);
      Alcotest.(check (list string))
        "admin sees admitted keeper and unattributed rejections, not hidden beta"
        [ "tool_a"; "tool_unattr" ]
        (tools_of admin_ev);
      let worker_ev = read ~caller:worker ~reads_keeper:(String.equal "alpha") in
      Alcotest.(check int) "worker scoped depth counts only alpha" 1
        (worker_ev |> member "approvalQueue" |> member "depth" |> to_int);
      Alcotest.(check (list string))
        "worker sees only admitted keeper rejections (no beta, no unattributed)"
        [ "tool_a" ]
        (tools_of worker_ev);
      let pat_ev = read ~caller:admin_pat ~reads_keeper:(String.equal "alpha") in
      Alcotest.(check int) "admin PAT scoped depth counts only alpha" 1
        (pat_ev |> member "approvalQueue" |> member "depth" |> to_int);
      Alcotest.(check (list string))
        "admin PAT sees only admitted keeper rejections (no unattributed)"
        [ "tool_a" ]
        (tools_of pat_ev);
      let redacted =
        "approval queue store is unavailable; the server's log says why"
      in
      Masc.Keeper_approval_queue.For_testing.with_unavailable_workspace ~base_path
        (fun () ->
          let admin_unavail =
            read ~caller:admin ~reads_keeper:(Fun.const true) |> member "approvalQueue"
          in
          Alcotest.(check string) "admin typename" "GateApprovalQueueUnavailable"
            (admin_unavail |> member "__typename" |> to_string);
          let admin_detail = admin_unavail |> member "operatorDetail" |> to_string in
          Alcotest.(check bool) "admin gets raw operatorDetail" true
            (String.trim admin_detail <> "" && not (String.equal admin_detail redacted));
          List.iter
            (fun (label, caller) ->
              let unavail =
                read ~caller ~reads_keeper:(Fun.const true) |> member "approvalQueue"
              in
              Alcotest.(check string) (label ^ ": typename")
                "GateApprovalQueueUnavailable"
                (unavail |> member "__typename" |> to_string);
              let detail = unavail |> member "operatorDetail" |> to_string in
              Alcotest.(check string) (label ^ ": redacted operatorDetail") redacted detail;
              Alcotest.(check bool) (label ^ ": detail hides base_path") false
                (String_util.contains_substring detail base_path))
            [ ("worker", worker); ("admin PAT", admin_pat) ]))

(* Query.keeperCheckpoints, keeperPromptCaptures, keeperToolCalls and
   keeperToolCallsByExecutionIds answer one Keeper's private records, as the GET
   reads of the same records do. Those REST reads ask the caller's private-read
   right for that Keeper and no stronger capability, so these fields declare
   CanReadState and leave the Keeper to the resolver's read judge. A
   judge that refuses the Keeper refuses the read for an Admin and a Worker
   alike. *)
let test_keeper_private_reads_declare_read_state_and_judge_the_keeper () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  let queries keeper =
    [ ( "keeperToolCalls"
      , Printf.sprintf "{ keeperToolCalls(keeper: \"%s\") { count } }" keeper )
    ; ( "keeperToolCallsByExecutionIds"
      , Printf.sprintf
          "{ keeperToolCallsByExecutionIds(keeper: \"%s\", executionIds: \
           [\"e1\"]) { tool } }"
          keeper )
    ; ( "keeperCheckpoints"
      , Printf.sprintf "{ keeperCheckpoints(keeper: \"%s\") { keeper } }" keeper )
    ; ( "keeperPromptCaptures"
      , Printf.sprintf "{ keeperPromptCaptures(keeper: \"%s\") { keeper } }"
          keeper )
    ]
  in
  List.iter
    (fun (field_name, _) ->
      Alcotest.(check bool)
        ("field_permissions declares Query." ^ field_name ^ " as CanReadState")
        true
        (List.exists
           (fun (parent, field, perm) ->
             parent = "Query"
             && field = field_name
             && perm = Graphql_field_permissions.Holds Masc_domain.CanReadState)
           Graphql_field_permissions.field_permissions))
    (queries "alpha");
  let errors_of ?reads_keeper ~caller query =
    let response =
      Masc_test_graphql.handle_query ~config ~caller ?reads_keeper ~query ()
    in
    Yojson.Safe.from_string response.body |> member "errors" |> to_list
  in
  let message_of_error err = err |> member "message" |> to_string in
  let code_of_error err =
    match err |> member "extensions" with
    | `Null -> None
    | ext -> ext |> member "code" |> to_string_option
  in
  List.iter
    (fun caller ->
      List.iter
        (fun (field_name, query) ->
          let errors =
            errors_of ~reads_keeper:(fun _ -> false) ~caller query
          in
          Alcotest.(check (list string))
            (field_name ^ ": a judge that refuses the Keeper refuses the read")
            [ "caller is not authorized for this Keeper" ]
            (List.map message_of_error errors);
          Alcotest.(check (list (option string)))
            (field_name ^ ": the refusal carries FORBIDDEN")
            [ Some "FORBIDDEN" ]
            (List.map code_of_error errors))
        (queries "unshared-keeper"))
    [ make_admin_caller ~narrowing:Auth.Unnarrowed ()
    ; make_worker_caller ~narrowing:Auth.Unnarrowed ()
    ];
  (* A Player holds no CanReadState, so the capability gate refuses it even
     when the Keeper read judge would admit the Keeper. *)
  let player =
    { (make_worker_caller ~narrowing:Auth.Unnarrowed ()) with
      Auth_gate.role = Masc_domain.Player
    }
  in
  List.iter
    (fun (field_name, query) ->
      Alcotest.(check (list (option string)))
        (field_name ^ ": a Player is refused before the Keeper is judged")
        [ Some "FORBIDDEN" ]
        (List.map code_of_error
           (errors_of ~reads_keeper:(fun _ -> true) ~caller:player query)))
    (queries "alpha")

(* Query.keeperFailedTurns reads the failed turns behind a Pulse chip from
   each Keeper's decision logs, the rotated one included. It keeps only
   [outcome = "error"] turn rows that wrote a cause, counts the rows it could
   not read and the failed rows without a cause, and counts a requested Keeper
   the caller may not read instead of leaving it out. *)
let test_keeper_failed_turns_reads_causes_from_decision_logs () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  let now = Unix.gettimeofday () in
  let row ?cause ?(event = "turn") ?(path = Some "autonomous_cycle") ?trace_id ?turn_id
      ?runtime ?error ~outcome ago =
    let opt name f = function Some v -> [ (name, f v) ] | None -> [] in
    Yojson.Safe.to_string
      (`Assoc
         ([ ("event", `String event)
          ; ("ts_unix", `Float (now -. ago))
          ; ("outcome", `String outcome)
          ]
          @ opt "execution_path" (fun p -> `String p) path
          @ opt "failure_cause" (fun c -> `String c) cause
          @ opt "trace_id" (fun t -> `String t) trace_id
          @ opt "turn_id" (fun t -> `Int t) turn_id
          @ opt "provider_context"
              (fun r -> `Assoc [ ("executed_runtime_id", `String r) ])
              runtime
          @ opt "error" (fun e -> `String e) error))
  in
  let two_days = 2. *. 86_400. in
  let write path lines =
    mkdir_p (Filename.dirname path);
    write_raw path (String.concat "\n" lines ^ "\n")
  in
  let log name = Masc.Keeper_types_support.keeper_decision_log_path config name in
  (* Oldest first, as the log is appended. *)
  write (log "alpha")
    [ row ~outcome:"error" ~cause:"timed_out" two_days
    ; row ~outcome:"rested" ~cause:"rate_limited" 400.
    ; row ~event:"tool_exec" ~outcome:"error" 300.
    ; row ~outcome:"success" 240.
    ; row ~outcome:"error" ~cause:"made_up" 180.
    ; "not json"
    ; "42"
    ; row ~outcome:"error" ~cause:"rate_limited" ~path:None 150.
    ; row ~outcome:"error" 120.
    ; row ~outcome:"error" ~cause:"rate_limited" ~trace_id:"t1" ~turn_id:3
        ~runtime:"rt-a" ~error:"429 Too Many Requests" 60.
    ];
  write (log "beta" ^ ".1")
    [ row ~outcome:"success" two_days
    ; row ~outcome:"error" ~cause:"timed_out" 3600.
    ];
  write (log "beta") [ row ~outcome:"error" ~cause:"network" 30. ];
  (* The live Pulse of alpha counts two failures; gamma's, hidden from the
     caller, is not added. *)
  List.iter
    (fun (keeper_name, outcome) ->
      Masc.Keeper_turn_pulse.record ~base_path:config.base_path ~keeper_name
        ~at:(now -. 10.) outcome)
    [ ("alpha", Masc.Keeper_turn_pulse.Turn_failed)
    ; ("alpha", Masc.Keeper_turn_pulse.Turn_failed)
    ; ("alpha", Masc.Keeper_turn_pulse.Turn_ok)
    ; ("gamma", Masc.Keeper_turn_pulse.Turn_failed)
    ];
  let response =
    Masc_test_graphql.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~reads_keeper:(fun keeper -> keeper <> "gamma")
      ~query:
        "{ keeperFailedTurns(keepers: [\"alpha\", \"beta\", \"gamma\", \"alpha\"]) \
         { windowStart turns { keeper traceId turnId cause executedRuntimeId error } \
         unreadableRows failedRowsWithoutCause pulseFailedTurns \
         knownSince { keeper knownSince } \
         hiddenKeepers } }"
      ()
  in
  let after = Unix.gettimeofday () in
  let json = Yojson.Safe.from_string response.body in
  Alcotest.(check bool) "no errors" true (json |> member "errors" = `Null);
  let answer = json |> member "data" |> member "keeperFailedTurns" in
  let turns = answer |> member "turns" |> to_list in
  Alcotest.(check (list (pair string string)))
    "failed turns with a cause, newest first, the rotated log included"
    [ ("beta", "NETWORK"); ("alpha", "RATE_LIMITED"); ("beta", "TIMED_OUT") ]
    (List.map
       (fun t ->
         (t |> member "keeper" |> to_string, t |> member "cause" |> to_string))
       turns);
  let alpha = List.nth turns 1 in
  Alcotest.(check (option string)) "traceId" (Some "t1")
    (alpha |> member "traceId" |> to_string_option);
  Alcotest.(check (option int)) "turnId" (Some 3)
    (alpha |> member "turnId" |> to_int_option);
  Alcotest.(check (option string)) "executedRuntimeId" (Some "rt-a")
    (alpha |> member "executedRuntimeId" |> to_string_option);
  Alcotest.(check (option string)) "error" (Some "429 Too Many Requests")
    (alpha |> member "error" |> to_string_option);
  Alcotest.(check int)
    "a line that is not JSON, one that is not an object, a row without an \
     execution path: the chip counts none of them"
    3
    (answer |> member "unreadableRows" |> to_int);
  Alcotest.(check int) "failed rows without a cause or with one this build does not know" 2
    (answer |> member "failedRowsWithoutCause" |> to_int);
  Alcotest.(check int) "the live Pulse failures of the Keepers read, at the same moment" 2
    (answer |> member "pulseFailedTurns" |> to_int);
  Alcotest.(check int) "gamma is counted, not left out" 1
    (answer |> member "hiddenKeepers" |> to_int);
  let window_start = answer |> member "windowStart" |> to_number in
  Alcotest.(check (list (pair string (float 0.))))
    "both logs reach back past the window start"
    [ ("alpha", window_start); ("beta", window_start) ]
    (List.map
       (fun k ->
         (k |> member "keeper" |> to_string, k |> member "knownSince" |> to_number))
       (answer |> member "knownSince" |> to_list));
  Alcotest.(check bool) "the window is the chip's 48 half-hour slots" true
    (Float.rem window_start 1800. = 0.
     && window_start > now -. 86_400.
     && window_start <= after -. 84_600.)

let test_worker_reads_admitted_keeper_records () =
  let module Log = Masc.Keeper_tool_call_log in
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  let keeper = "alpha" in
  Masc_test_deps.declare_fixture_keeper ~base_path
    ~sandbox_profile:(Some Masc.Keeper_types_profile.Docker) ~sandbox_image:"base" keeper;
  let meta =
    ok_or_fail "Keeper fixture"
      (Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String keeper ]))
  in
  ok_or_fail "Keeper snapshot" (Masc.Keeper_meta_store.replace_snapshot config meta);
  let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  Masc.Keeper_prompt_capture.write ~config ~keeper ~trace_id ~absolute_turn:1
    ~ordinary_memory_ids:None
    ~assembly:(Masc.Keeper_context_assembly.assemble ~dynamic_context_partition:None
      ~existing_extra_system_context:None ~blocks:[]);
  Fun.protect
    ~finally:(fun () ->
      Option.iter (fun ledger_dir -> Keeper_tool_call_index.forget_for_ledger ~ledger_dir)
        (Log.store_dir ());
      Log.reset_for_testing ())
  @@ fun () ->
  Log.init ~base_path ();
  let log =
    match Log.current_log_path () with
    | Some path -> path
    | None -> Alcotest.fail "no tool call ledger"
  in
  mkdir_p (Filename.dirname log);
  Test_file_fixture.append_bytes log
    "{\"keeper\":\"alpha\",\"tool\":\"Read\",\"execution_id\":\"e1\",\"ts\":1700.5}\n";
  let caller = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let query = {|
    {
      keeperCheckpoints(keeper: "alpha") { keeper traceId }
      keeperPromptCaptures(keeper: "alpha") { entries { traceId } }
      keeperToolCalls(keeper: "alpha") { calls { tool } }
      keeperToolCallsByExecutionIds(keeper: "alpha", executionIds: ["e1"]) { tool }
    }
  |} in
  let response =
    Masc_test_graphql.handle_query ~config ~caller ~reads_keeper:(String.equal keeper) ~query ()
  in
  let json = Yojson.Safe.from_string response.body in
  if response.status <> `OK || member "errors" json <> `Null then
    Alcotest.failf "Worker read failed: %s" response.body;
  let data = member "data" json in
  let checkpoints = member "keeperCheckpoints" data in
  Alcotest.(check string) "checkpoint owner" keeper (member "keeper" checkpoints |> to_string);
  Alcotest.(check string) "checkpoint trace" trace_id
    (member "traceId" checkpoints |> to_string);
  let strings key rows = List.map (fun row -> member key row |> to_string) (to_list rows) in
  Alcotest.(check (list string)) "prompt trace" [ trace_id ]
    (data |> member "keeperPromptCaptures" |> member "entries" |> strings "traceId");
  Alcotest.(check (list string)) "recent calls" [ "Read" ]
    (data |> member "keeperToolCalls" |> member "calls" |> strings "tool");
  Alcotest.(check (list string)) "call by execution id" [ "Read" ]
    (data |> member "keeperToolCallsByExecutionIds" |> strings "tool")

(* Query.keeperLateApprovalAttempts is an operator read. An Admin gets the
   workspace's attempts, a Player is refused. *)
let test_keeper_late_approval_attempts_query () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  Alcotest.(check bool)
    "field_permissions declares Query.keeperLateApprovalAttempts as CanAdmin"
    true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query"
         && field = "keeperLateApprovalAttempts"
         && perm = Graphql_field_permissions.Holds Masc_domain.CanAdmin)
       Graphql_field_permissions.field_permissions);
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let listed =
    exec_ok ~config ~caller:admin
      "{ keeperLateApprovalAttempts { __typename ... on \
       KeeperLateApprovalAttempts { attempts { consumeId } } } }"
    |> member "data" |> member "keeperLateApprovalAttempts"
  in
  Alcotest.(check string)
    "an Admin gets the attempts member" "KeeperLateApprovalAttempts"
    (listed |> member "__typename" |> to_string);
  Alcotest.(check int)
    "a fresh store has no uncertain attempt" 0
    (listed |> member "attempts" |> to_list |> List.length);
  let player =
    { (make_worker_caller ~narrowing:Auth.Unnarrowed ()) with
      Auth_gate.role = Masc_domain.Player }
  in
  let denied =
    exec_ok ~config ~caller:player
      "{ keeperLateApprovalAttempts { __typename } }"
  in
  Alcotest.(check bool)
    "a Player is refused" true
    (List.length (denied |> member "errors" |> to_list) >= 1)

let suites =
  let open Alcotest in
  [ ( "keeperCosts"
    , [ test_case "hands the reader's window over typed and carries its refusal"
            `Quick test_keeper_costs_query
      ; test_case "filters per-Keeper rows through reads_keeper for Workers and Admins"
            `Quick test_keeper_costs_filters_by_reads_keeper
      ] )
  ; ( "keeperEfficiency"
    , [ test_case "filters keepers, fleet totals, and daysCovered through reads_keeper"
            `Quick test_keeper_efficiency_filters_by_reads_keeper
      ] )
  ; ( "keeperGatewaySpend"
    , [ test_case "answers an empty ledger as an empty window and refuses a window outside the kept days"
            `Quick test_keeper_gateway_spend_query
      ; test_case "puts a request's label, counts and allowance on the fields of its row"
            `Quick test_keeper_gateway_spend_rows_reach_their_fields
      ; test_case "filters rows and daysWithRows through reads_keeper"
            `Quick test_keeper_gateway_spend_filters_by_reads_keeper
      ] )
  ; ( "toolSeries"
    , [ test_case "hands the chart's buckets, totals and top tools over typed, and passes width, span, offset and tool through"
            `Quick test_tool_series_query
      ] )
  ; ( "keeperLateApprovalAttempts"
    , [ test_case "Admin lists the attempts and a Player is refused"
            `Quick test_keeper_late_approval_attempts_query
      ] )
  ; ( "keeperPrivateReads"
    , [ test_case "four Keeper record reads declare CanReadState and are judged per Keeper"
            `Quick test_keeper_private_reads_declare_read_state_and_judge_the_keeper
      ; test_case "Worker reads four record views for an admitted Keeper"
            `Quick test_worker_reads_admitted_keeper_records
      ; test_case "failed turns carry causes and count what they leave out"
            `Quick test_keeper_failed_turns_reads_causes_from_decision_logs
      ] )
  ; ( "gateToolEvents"
    , [ test_case "window default and clamp, readable queue member" `Quick
            test_gate_tool_events_query
      ; test_case "filters queue and rejections by reads_keeper and redacts operatorDetail for non-admins"
            `Quick test_gate_tool_events_filters_and_redacts_operator_detail
      ] )
  ]
