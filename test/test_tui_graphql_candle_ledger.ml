(** End-to-end TUI GraphQL contract test for [Query.candleLedger].

    Exercises the exact percent-encoded [GET /graphql?query=...] URLs built by
    [Wire_candle.candle_ledger_path] against live [Masc_test_graphql.handle_query]
    and decodes the server's JSON responses through the TUI ATD decoder
    ([Wire_candle.decode_candle_ledger_read] and [Wire_candle.decode_candle_ledger]). *)

open Masc
module Wire_candle = Masc_tui_protocol.Wire_candle
module Candle_query = Masc_tui_protocol.Candle_ledger_graphql_query

let ok_or_fail label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: %s" label msg

let expect_err label = function
  | Ok _ -> Alcotest.failf "%s: expected Error, got Ok" label
  | Error msg -> msg

let temp_dir () =
  let dir = Filename.temp_file "test_tui_graphql_candle_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o700;
  try Unix.realpath dir with Unix.Unix_error _ -> dir

let rec mkdir_p path =
  if Sys.file_exists path then ()
  else begin
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let write_file path content =
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun ch -> Out_channel.output_string ch content)

let candle_time s =
  match Candle_time.of_rfc3339 s with
  | Ok t -> t
  | Error err -> Alcotest.failf "Candle_time.of_rfc3339 %S: %s" s err

let with_workspace f =
  Config_dir_resolver.reset ();
  let base_path = temp_dir () in
  let config = Workspace.default_config base_path in
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  ignore (Workspace.init config ~agent_name:None : string);
  Fun.protect
    ~finally:(fun () ->
      ignore (Workspace.reset config);
      Config_dir_resolver.reset ();
      Fs_compat.clear_fs ();
      Masc_test_deps.cleanup_test_workspace base_path)
    (fun () -> f ~base_path ~config)

let worker_caller () : Auth_gate.authenticated =
  { (Masc_test_deps.operator_caller ()) with
    Auth_gate.role = Masc_domain.Worker
  ; narrowing = Auth.Unnarrowed
  }

let player_caller () : Auth_gate.authenticated =
  { (Masc_test_deps.operator_caller ()) with
    Auth_gate.role = Masc_domain.Player
  ; narrowing = Auth.Unnarrowed
  }

let exec_get_path ~config ?(caller = Masc_test_deps.operator_caller ()) path =
  Alcotest.(check bool)
    "GET path uses /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query=" path);
  Alcotest.(check bool)
    "GET path fits 7500B URL budget" true
    (String.length path <= 7500);
  let uri = Uri.of_string path in
  let query =
    match Uri.get_query_param uri "query" with
    | Some q -> q
    | None -> Alcotest.failf "missing query param in %s" path
  in
  let variables_json =
    Option.map Yojson.Safe.from_string (Uri.get_query_param uri "variables")
  in
  let resp =
    Masc_test_graphql.handle_query ~config ~caller
      ~reads_keeper:(Fun.const false) ?variables_json ~allow_mutations:false
      ~query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK for %s, got 400: %s" path resp.body);
  Yojson.Safe.from_string resp.body

let enable_candle ~base_path =
  let path = Config_dir_resolver.candle_toml_path_for_base_path ~base_path in
  write_file path
    {|half_life = "off"
[payout]
weight_max = 10
deduction_rate = 10
deduction_floor = 200
share_rounding = "largest_remainder"
remainder_tie_break = "name_ascending"
deduction_rounding = "down"
[payout.grade_criteria]
trivial = "Minor adjustment"
small = "Bounded change"
medium = "Connected feature"
large = "Cross-feature work"
epic = "System outcome"
[payout.grades_milli]
trivial = 1000
small = 2000
medium = 3000
large = 4000
epic = 5000
|}

let append_events ~base_path events =
  match Candle_ledger.update ~base_path (fun _view -> Ok (events, ())) with
  | Ok () -> ()
  | Error err ->
      Alcotest.failf "Candle_ledger.update failed: %s"
        (Candle_ledger.update_error_to_string Fun.id err)

let test_candle_ledger_live_roundtrip () =
  with_workspace @@ fun ~base_path ~config ->
  (* 1. Missing ledger -> Candle_ledger_ready with Ledger_missing (Worker CanReadState) *)
  let missing_json =
    exec_get_path ~config ~caller:(worker_caller ())
      (Wire_candle.candle_ledger_path ~limit:50 ())
  in
  let missing_ledger =
    ok_or_fail "decode missing candle ledger"
      (Wire_candle.decode_candle_ledger missing_json)
  in
  Alcotest.(check bool) "ledger_state is Ledger_missing" true
    (missing_ledger.ledger_state = Wire_candle.Ledger_missing);
  Alcotest.(check int) "total_events is 0" 0 missing_ledger.total_events;
  Alcotest.(check bool) "no candle.toml: candles off, no decay" true
    (missing_ledger.policy_configuration = Wire_candle.Configuration_off
     && missing_ledger.half_life = Wire_candle.Half_life_off);
  (* 2. Populated ledger with 64-bit decimal milli values, purchase, gift, snapshot, unattributed *)
  enable_candle ~base_path;
  let item =
    match Keeper_portrait_item.all with
    | hd :: _ -> hd
    | [] -> Alcotest.fail "Keeper_portrait_item.all must be non-empty"
  in
  let item_id = Keeper_portrait_item.id item in
  let t0 = candle_time "2026-09-20T00:00:00Z" in
  let t_goal_created = candle_time "2026-09-20T01:00:00Z" in
  let t_passed = candle_time "2026-09-28T06:32:00Z" in
  let t_confirmed = candle_time "2026-09-29T06:05:00Z" in
  let big_grant = 5_000_000_000 in
  append_events ~base_path
    [ { Candle_event.at = t0
      ; body = Candle_event.Half_life_set Candle_decay.Off
      }
    ; { Candle_event.at = candle_time "2026-09-29T06:01:00Z"
      ; body =
          Candle_event.Granted
            { keeper = "alpha"; amount_milli = big_grant; reason = "seed-64bit" }
      }
    ; { Candle_event.at = candle_time "2026-09-29T06:02:00Z"
      ; body =
          Candle_event.Purchased
            { keeper = "alpha"; item; amount_milli = 500; equipped = true }
      }
    ; { Candle_event.at = candle_time "2026-09-29T06:03:00Z"
      ; body =
          Candle_event.Gifted
            { from_keeper = "alpha"
            ; to_keeper = "beta"
            ; amount_milli = 1_000
            ; reason = "pair-review"
            }
      }
    ; { Candle_event.at = candle_time "2026-09-29T06:04:00Z"
      ; body =
          Candle_event.Snapshot
            { goal_id = "goal-unattr"
            ; request_id = "req-1"
            ; verification_run_id = "run-1"
            ; criterion_revision = "rev-1"
            ; passed_at = t_passed
            ; goal_created_at = t_goal_created
            ; due_date = None
            ; title = "Zero linked tasks goal"
            ; measure = Goal_measure_fixture.done_when "done"
            ; procedure = "tests"
            ; linked_task_ids = []
            }
      }
    ; { Candle_event.at = t_confirmed
      ; body =
          Candle_event.Payout_owed
            { goal_id = "goal-unattr"
            ; request_id = "req-1"
            ; verification_run_id = "run-1"
            ; passed_at = t_passed
            ; confirmed_at = t_confirmed
            }
      }
    ; { Candle_event.at = t_confirmed
      ; body =
          Candle_event.Candidates_fenced
            { goal_id = "goal-unattr"
            ; request_id = "req-1"
            ; verification_run_id = "run-1"
            ; tasks = []
            ; candidate_task_ids = []
            ; candidate_keepers = []
            ; candidate_task_keepers = []
            }
      }
    ; { Candle_event.at = candle_time "2026-09-29T06:07:00Z"
      ; body =
          Candle_event.Unattributed
            { goal_id = "goal-unattr"
            ; request_id = "req-1"
            ; verification_run_id = "run-1"
            ; reason = Candle_event.No_candidates
            }
      }
    ];
  let present_json =
    exec_get_path ~config ~caller:(worker_caller ())
      (Wire_candle.candle_ledger_path ~limit:50 ())
  in
  let ledger =
    ok_or_fail "decode populated candle ledger"
      (Wire_candle.decode_candle_ledger present_json)
  in
  Alcotest.(check bool) "ledger_state is Ledger_present" true
    (ledger.ledger_state = Wire_candle.Ledger_present);
  Alcotest.(check int) "total_events" 8 ledger.total_events;
  Alcotest.(check bool) "candle.toml with half_life off: candles on, no decay" true
    (ledger.policy_configuration = Wire_candle.Configuration_enabled
     && ledger.half_life = Wire_candle.Half_life_off);
  Alcotest.(check string) "issued_milli preserves 64-bit"
    (string_of_int big_grant) ledger.issued_milli;
  Alcotest.(check int) "diagnostics unattributed_count" 1
    ledger.diagnostics.unattributed_count;
  Alcotest.(check int) "diagnostics zero_linked_tasks_goals" 1
    ledger.diagnostics.zero_linked_tasks_goals;
  let alpha =
    match List.find_opt (fun (b : Wire_candle.candle_balance_row) -> b.keeper = "alpha") ledger.balances with
    | Some row -> row
    | None -> Alcotest.fail "expected alpha balance row"
  in
  Alcotest.(check int) "alpha 64-bit balance_milli" (big_grant - 1_500)
    alpha.balance_milli;
  Alcotest.(check (list string)) "alpha owned_items" [ item_id ]
    alpha.owned_items;
  Alcotest.(check int) "recent_events count" 8 (List.length ledger.recent_events);
  (* 3. Limit clamping via Wire_candle.candle_ledger_path ~limit:2 *)
  let limited_json =
    exec_get_path ~config ~caller:(worker_caller ())
      (Wire_candle.candle_ledger_path ~limit:2 ())
  in
  let limited_ledger =
    ok_or_fail "decode limited candle ledger"
      (Wire_candle.decode_candle_ledger limited_json)
  in
  Alcotest.(check int) "limit=2 caps recent_events" 2
    (List.length limited_ledger.recent_events);
  (* 4. A candle.toml that does not read -> disabled, with the server's reason *)
  write_file (Config_dir_resolver.candle_toml_path_for_base_path ~base_path)
    "half_life = 1.5\n";
  let disabled_ledger =
    exec_get_path ~config ~caller:(worker_caller ())
      (Wire_candle.candle_ledger_path ~limit:50 ())
    |> Wire_candle.decode_candle_ledger
    |> ok_or_fail "decode candle ledger with a broken candle.toml"
  in
  Alcotest.(check bool) "disabled carries the server's reason" true
    (match disabled_ledger.policy_configuration, Candle_config.load ~base_path with
     | Wire_candle.Configuration_disabled { reason }, Candle_config.Disabled { reason = told } ->
         String.equal reason told
     | _ -> false);
  (* 5. Corrupt ledger file -> Candle_ledger_unavailable union *)
  write_file (Candle_ledger.path ~base_path) "{not-valid-json\n";
  let corrupt_json =
    exec_get_path ~config ~caller:(worker_caller ())
      (Wire_candle.candle_ledger_path ())
  in
  (match
     ok_or_fail "decode corrupt candle ledger read"
       (Wire_candle.decode_candle_ledger_read corrupt_json)
   with
   | Wire_candle.Candle_ledger_unavailable { reason } ->
       Alcotest.(check bool) "corrupt reason non-empty" true
         (String.length reason > 0)
   | Wire_candle.Candle_ledger_ready _ ->
       Alcotest.fail "expected Candle_ledger_unavailable");
  ignore
    (expect_err "decode_candle_ledger fails closed on unavailable"
       (Wire_candle.decode_candle_ledger corrupt_json));
  (* 6. Player denied CanReadState -> GraphQL error *)
  let denied_json =
    exec_get_path ~config ~caller:(player_caller ())
      (Wire_candle.candle_ledger_path ~limit:50 ())
  in
  ignore
    (expect_err "Player denied Query.candleLedger"
       (Wire_candle.decode_candle_ledger_read denied_json))

let test_operation_name_no_bare_id_and_url_budget () =
  Alcotest.(check string) "candleLedger op name" "TuiCandleLedgerQuery"
    Candle_query.operation_name;
  let p_none = Wire_candle.candle_ledger_path () in
  let p_50 = Wire_candle.candle_ledger_path ~limit:50 () in
  Alcotest.(check bool) "GET URL (limit=None) <= 7500B" true
    (String.length p_none <= 7500);
  Alcotest.(check bool) "GET URL (limit=50) <= 7500B" true
    (String.length p_50 <= 7500);
  let tokens =
    Candle_query.compact_query
    |> String.map (fun c ->
           match c with
           | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' -> c
           | _ -> ' ')
    |> String.split_on_char ' '
  in
  Alcotest.(check bool) "zero bare id token in query" false
    (List.exists (String.equal "id") tokens)

let () =
  Alcotest.run "test_tui_graphql_candle_ledger"
    [ ( "candle_ledger"
      , [ Alcotest.test_case
            "Query.candleLedger live roundtrip (Missing/Present/Limit/Unavailable/RBAC)"
            `Quick test_candle_ledger_live_roundtrip
        ; Alcotest.test_case "GET URL budgets, 0 bare id, operation metadata"
            `Quick test_operation_name_no_bare_id_and_url_budget
        ] )
    ]
