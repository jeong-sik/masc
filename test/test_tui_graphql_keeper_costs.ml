(** TUI GraphQL [Query.keeperCosts] contract test.

    Runs the query generated from
    [lib/masc_tui/protocol/keeper_costs_graphql/keeper_costs_graphql.atd]
    against the live [Masc.Graphql_api.handle_query] and decodes the server's
    answer through [Masc_tui_protocol.Wire_runtime.decode_keeper_costs_window].
    A field the ATD selects that the schema does not have fails the live case.
    A sum the server leaves null reads as [Observed.absent], not as 0, and the
    three sample counts fold into the row's reported and missing counts. *)

module Graphql_api = Masc.Graphql_api
module Workspace = Masc.Workspace
module Keeper_cost_view = Masc.Keeper_cost_view
module Wire_runtime = Masc_tui_protocol.Wire_runtime
module Costs_query = Masc_tui_protocol.Keeper_costs_graphql_query
module Observed = Masc_tui_core.Observed
module Clock = Masc_tui_core.Clock

let t0 = Clock.Mono.of_ns 1_000_000_000L

let temp_dir () =
  let dir = Filename.temp_file "test_tui_graphql_keeper_costs_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then (
        Array.iter (fun name -> rm (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path)
      else Unix.unlink path
  in
  try rm dir with _ -> ()

let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      f ~config)

let counts reported unreported unread : Keeper_cost_view.sample_counts =
  { reported; unreported; unread }

let whole_read =
  Keeper_cost_view.Read { malformed_rows = 0; unread_turn_rows = 0 }

let row ?(metrics_read = whole_read) ?total_input_tokens ?total_output_tokens
    ?cache_read_tokens
    ?cache_creation_tokens ?cache_hit_pct ?p50_latency_ms ?p95_latency_ms
    keeper_name ~total_cost_usd ~total_tokens ~cost_samples ~tokens_samples
    ~sample_count : Keeper_cost_view.keeper_row =
  { keeper_name
  ; total_cost_usd
  ; cost_samples
  ; total_input_tokens
  ; total_output_tokens
  ; total_tokens
  ; cache_read_tokens
  ; cache_creation_tokens
  ; cache_hit_pct
  ; tokens_samples
  ; p50_latency_ms
  ; p95_latency_ms
  ; sample_count
  ; metrics_read
  }

let fixture ~window_minutes : (Keeper_cost_view.t, string) result =
  Ok
    { Keeper_cost_view.keepers =
        [ row ~total_input_tokens:180 ~total_output_tokens:120
            ~cache_read_tokens:90 ~cache_creation_tokens:10
            ~cache_hit_pct:50.0 ~p50_latency_ms:120.5 ~p95_latency_ms:450.25
            "alpha" ~total_cost_usd:(Some 1.5) ~total_tokens:(Some 300)
            ~cost_samples:(counts 2 1 1) ~tokens_samples:(counts 3 1 0)
            ~sample_count:4
        ; row "beta" ~total_cost_usd:None ~total_tokens:None
            ~cost_samples:(counts 0 2 0) ~tokens_samples:(counts 0 2 0)
            ~sample_count:2
        ; row "gamma" ~total_cost_usd:(Some 0.5) ~total_tokens:(Some 10)
            ~cost_samples:(counts 1 0 0) ~tokens_samples:(counts 1 0 0)
            ~sample_count:1
            ~metrics_read:(Read { malformed_rows = 1; unread_turn_rows = 0 })
        ; row "delta" ~total_cost_usd:None ~total_tokens:None
            ~cost_samples:(counts 0 0 0) ~tokens_samples:(counts 0 0 0)
            ~sample_count:0
            ~metrics_read:(Failed { reason = "/srv/metrics/delta: permission denied" })
        ]
    ; window_minutes
    ; generated_at = 1790000000.5
    ; reconciliation =
        { keeper_attributed_usd = 1.5
        ; cost_reported_turns = 2
        ; subscription_zero_cost_turns = 3
        ; unread_cost_turns = 1
        ; total_turns = 6
        }
    }

let test_query_fits_get_budget () =
  let path = Wire_runtime.keeper_costs_path ~window_minutes:1440 in
  Alcotest.(check bool) "keeper_costs_path uses GET /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query=" path);
  Alcotest.(check bool) "keeper_costs_path well under the 7500-char GET limit" true
    (String.length path < 7500);
  Alcotest.(check string) "operation_name" "TuiKeeperCostsQuery"
    Costs_query.operation_name;
  Alcotest.(check bool) "a window below one minute is asked as one" true
    (Wire_runtime.keeper_costs_path ~window_minutes:0
     = Wire_runtime.keeper_costs_path ~window_minutes:1)

(* The server accepts the generated query and its answer decodes: a Keeper
   whose sums were reported carries them known, one whose samples all said
   null carries them absent, and the counts fold into reported and missing. *)
let test_live_roundtrip_via_atdgen () =
  with_workspace @@ fun ~config ->
  let resp =
    Graphql_api.handle_query ~config
      ~caller:(Masc_test_deps.operator_caller ())
      ~keeper_costs:fixture ~allow_mutations:false
      ~variables_json:(`Assoc [ ("windowMinutes", `Int 60) ])
      ~query:Costs_query.compact_query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400: %s" resp.body);
  let window =
    match
      Wire_runtime.decode_keeper_costs_window ~observed_at:t0
        (Yojson.Safe.from_string resp.body)
    with
    | Ok w -> w
    | Error msg -> Alcotest.failf "decode_keeper_costs_window failed: %s" msg
  in
  Alcotest.(check int) "the window is the one asked for" 60 window.window_minutes;
  Alcotest.(check (float 0.0)) "generatedAt is the reader's" 1790000000.5
    window.generated_at_unix;
  Alcotest.(check (list string)) "rows keep the reader's order"
    [ "alpha"; "beta"; "gamma"; "delta" ]
    (List.map (fun (r : Wire_runtime.keeper_cost_row) -> r.keeper_name) window.rows);
  let find name =
    List.find
      (fun (r : Wire_runtime.keeper_cost_row) -> r.keeper_name = name)
      window.rows
  in
  let alpha = find "alpha" and beta = find "beta" in
  Alcotest.(check (option int)) "a reported token sum is known" (Some 300)
    (Observed.to_option alpha.total_tokens);
  Alcotest.(check (option (float 0.0))) "a reported cost sum is known" (Some 1.5)
    (Observed.to_option alpha.total_cost_usd);
  Alcotest.(check int) "sample count" 4 alpha.sample_count;
  Alcotest.(check (pair int int)) "tokens: reported and missing (null + unread)"
    (3, 1)
    (alpha.tokens_reported_samples, alpha.tokens_missing_samples);
  Alcotest.(check (pair int int)) "cost: reported and missing (null + unread)"
    (2, 2)
    (alpha.cost_reported_samples, alpha.cost_missing_samples);
  (* [absent], not [unreported] and not a known 0: the server answered and
     said no sample reported it. *)
  let is_absent = function Observed.Absent -> true | _ -> false in
  Alcotest.(check bool) "a token sum no sample reported is absent" true
    (is_absent beta.total_tokens);
  Alcotest.(check bool) "a cost sum no sample reported is absent" true
    (is_absent beta.total_cost_usd);
  Alcotest.(check (pair int int)) "a row of nulls counts them as missing" (0, 2)
    (beta.cost_reported_samples, beta.cost_missing_samples);
  Alcotest.(check bool) "records read whole" false alpha.rows_unread;
  let gamma = find "gamma" and delta = find "delta" in
  Alcotest.(check (option (float 0.0))) "a sum of partly read records is a floor"
    (Some 0.5)
    (Observed.to_option gamma.total_cost_usd);
  Alcotest.(check bool) "and says some records are missing" true gamma.rows_unread;
  Alcotest.(check (list bool)) "sums of records that could not be read failed"
    [ true; true ]
    [ Observed.is_failed delta.total_tokens
    ; Observed.is_failed delta.total_cost_usd
    ]

let decode body =
  Wire_runtime.decode_keeper_costs_window ~observed_at:t0
    (Yojson.Safe.from_string body)

(* An answer the TUI cannot read is an error, never an empty list of rows. *)
let test_unreadable_answers_are_errors () =
  let is_error label body =
    match decode body with
    | Error _ -> ()
    | Ok _ -> Alcotest.failf "%s: expected an error" label
  in
  is_error "GraphQL errors"
    {|{"errors":[{"message":"Keeper costs reader is not configured"}],"data":null}|};
  is_error "no keeperCosts" {|{"data":{}}|};
  is_error "a count missing"
    {|{"data":{"keeperCosts":{"windowMinutes":60,"generatedAt":1.0,"keepers":[{"keeperName":"a","recordsRead":"COMPLETE","sampleCount":1,"totalTokens":null,"totalCostUsd":null,"tokensSamples":{"reported":0,"unreported":1},"costSamples":{"reported":0,"unreported":1,"unread":0}}]}}}|};
  is_error "a sum of another type"
    {|{"data":{"keeperCosts":{"windowMinutes":60,"generatedAt":1.0,"keepers":[{"keeperName":"a","recordsRead":"COMPLETE","sampleCount":1,"totalTokens":"many","totalCostUsd":null,"tokensSamples":{"reported":0,"unreported":1,"unread":0},"costSamples":{"reported":0,"unreported":1,"unread":0}}]}}}|}

let test_extended_keeper_cost_row_fields () =
  with_workspace @@ fun ~config ->
  let open Yojson.Safe.Util in
  let query =
    "query Q($w: Int!) { keeperCosts(windowMinutes: $w) { keepers { \
     keeperName totalInputTokens totalOutputTokens p50LatencyMs p95LatencyMs \
     cacheReadTokens cacheCreationTokens cacheHitPct } } }"
  in
  let resp =
    Graphql_api.handle_query ~config
      ~caller:(Masc_test_deps.operator_caller ())
      ~keeper_costs:fixture ~allow_mutations:false
      ~variables_json:(`Assoc [ ("w", `Int 60) ])
      ~query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400: %s" resp.body);
  let json = Yojson.Safe.from_string resp.body in
  Alcotest.(check int) "no GraphQL errors" 0
    (match json |> member "errors" with `Null -> 0 | e -> List.length (to_list e));
  let keepers =
    json |> member "data" |> member "keeperCosts" |> member "keepers" |> to_list
  in
  let by_name name =
    List.find (fun r -> r |> member "keeperName" |> to_string = name) keepers
  in
  let alpha = by_name "alpha" and beta = by_name "beta" in
  Alcotest.(check int) "alpha totalInputTokens" 180
    (alpha |> member "totalInputTokens" |> to_int);
  Alcotest.(check int) "alpha totalOutputTokens" 120
    (alpha |> member "totalOutputTokens" |> to_int);
  Alcotest.(check (float 0.0)) "alpha p50LatencyMs" 120.5
    (alpha |> member "p50LatencyMs" |> to_float);
  Alcotest.(check (float 0.0)) "alpha p95LatencyMs" 450.25
    (alpha |> member "p95LatencyMs" |> to_float);
  Alcotest.(check int) "alpha cacheReadTokens" 90
    (alpha |> member "cacheReadTokens" |> to_int);
  Alcotest.(check int) "alpha cacheCreationTokens" 10
    (alpha |> member "cacheCreationTokens" |> to_int);
  Alcotest.(check (float 0.0)) "alpha cacheHitPct" 50.0
    (alpha |> member "cacheHitPct" |> to_float);
  List.iter
    (fun field ->
      Alcotest.(check bool) ("beta " ^ field ^ " stays null") true
        (beta |> member field = `Null))
    [ "totalInputTokens"
    ; "totalOutputTokens"
    ; "p50LatencyMs"
    ; "p95LatencyMs"
    ; "cacheReadTokens"
    ; "cacheCreationTokens"
    ; "cacheHitPct"
    ]

let () =
  Alcotest.run "TUI GraphQL keeper costs"
    [ ( "contract"
      , [ Alcotest.test_case "the query fits the GET budget" `Quick
            test_query_fits_get_budget
        ; Alcotest.test_case "the server's answer decodes through atdgen" `Quick
            test_live_roundtrip_via_atdgen
        ; Alcotest.test_case "extended token, cache and latency fields resolve"
            `Quick test_extended_keeper_cost_row_fields
        ; Alcotest.test_case "an unreadable answer is an error" `Quick
            test_unreadable_answers_are_errors
        ] )
    ]
