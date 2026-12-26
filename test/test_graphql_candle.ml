(** Tests for standalone [Graphql_candle]
    ([Query.candleLedger], [Query.goalCandle]). *)

open Masc

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_candle_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o700;
  try Unix.realpath dir with Unix.Unix_error _ -> dir

let rec mkdir_p path =
  if Sys.file_exists path then ()
  else begin
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let cleanup_dir dir =
  try Fs_compat.remove_tree dir with Unix.Unix_error _ | Sys_error _ -> ()

let write_file path content =
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun ch -> Out_channel.output_string ch content)

let id_or_fail label = function
  | Ok v -> v
  | Error err -> Alcotest.failf "%s: %s" label (Authz_id.error_to_string err)

let candle_time s =
  match Candle_time.of_rfc3339 s with
  | Ok t -> t
  | Error err -> Alcotest.failf "Candle_time.of_rfc3339 %S: %s" s err

let with_workspace f =
  let base_path = temp_dir () in
  let config = Workspace.default_config base_path in
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  ignore (Workspace.init config ~agent_name:None);
  Fun.protect
    ~finally:(fun () ->
      ignore (Workspace.reset config);
      Fs_compat.clear_fs ();
      cleanup_dir base_path)
    (fun () -> f ~base_path ~config)

let exec_ok ~config ?(caller = Masc_test_deps.operator_caller ())
    ?reads_keeper ?variables_json query =
  let resp =
    Masc_test_graphql.handle_query ~config ~caller ?reads_keeper ?variables_json
      ~allow_mutations:false ~query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400: %s" resp.body);
  Yojson.Safe.from_string resp.body

let error_list json =
  let open Yojson.Safe.Util in
  match json |> member "errors" with `Null -> [] | errs -> to_list errs

let extension_code err =
  let open Yojson.Safe.Util in
  match err |> member "extensions" with
  | `Assoc _ as ext -> ext |> member "code" |> to_string_option
  | `Null | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `String _ ->
      None

let enable_candle ~base_path ~half_life_toml =
  let path = Config_dir_resolver.candle_toml_path_for_base_path ~base_path in
  if not (String.starts_with ~prefix:base_path path) then
    Alcotest.failf "candle.toml path %s escaped test workspace %s" path base_path;
  write_file path
    (Printf.sprintf
       {|half_life = %s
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
       half_life_toml)

let append_events ~base_path events =
  match Candle_ledger.update ~base_path (fun _view -> Ok (events, ())) with
  | Ok () -> ()
  | Error err ->
      Alcotest.failf "Candle_ledger.update failed: %s"
        (Candle_ledger.update_error_to_string Fun.id err)

let make_worker_caller () =
  { (Masc_test_deps.operator_caller ()) with
    Auth_gate.role = Masc_domain.Worker
  ; narrowing = Auth.Unnarrowed
  }

let make_player_caller () =
  { (Masc_test_deps.operator_caller ()) with
    Auth_gate.role = Masc_domain.Player
  ; narrowing = Auth.Unnarrowed
  }

let make_narrowed_worker_no_read () =
  let ps_id =
    id_or_fail "ps_id"
      (Authz_types.Permission_set_id.of_string "ps-candle-no-read")
  in
  { (Masc_test_deps.operator_caller ()) with
    Auth_gate.role = Masc_domain.Worker
  ; narrowing =
      Auth.Narrowed_by
        { permission_set_id = ps_id
        ; name = "broadcast-only"
        ; permissions =
            Authz_permission_set_event.Permissions.of_list
              [ Masc_domain.CanBroadcast ]
        }
  }

(* 1. RBAC parity: candleLedger requires CanReadState, goalCandle requires CanAdmin.
      Denials carry extensions.code = "FORBIDDEN"; blank goalId omits extensions. *)
let test_authz_and_error_extensions () =
  with_workspace @@ fun ~base_path ~config ->
  Alcotest.(check bool)
    "field_permissions declares Query.candleLedger as CanReadState" true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query" && field = "candleLedger"
         && perm = Graphql_field_permissions.Holds Masc_domain.CanReadState)
       Graphql_field_permissions.field_permissions);
  Alcotest.(check bool)
    "field_permissions declares Query.goalCandle as CanAdmin" true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query" && field = "goalCandle"
         && perm = Graphql_field_permissions.Holds Masc_domain.CanAdmin)
       Graphql_field_permissions.field_permissions);
  let worker = make_worker_caller () in
  let player = make_player_caller () in
  let narrowed = make_narrowed_worker_no_read () in
  let ledger_q = "{ candleLedger { __typename } }" in
  let masc_root = Workspace.masc_dir config in
  let goal_q =
    Printf.sprintf
      {|{ goalCandle(goalId: "goal-1", expectedBasePath: %S, expectedMascRoot: %S) { __typename } }|}
      base_path masc_root
  in
  (* Worker is allowed on candleLedger (CanReadState), denied FORBIDDEN on goalCandle (CanAdmin). *)
  let open Yojson.Safe.Util in
  let worker_ledger = exec_ok ~config ~caller:worker ledger_q in
  Alcotest.(check int) "worker allowed on candleLedger" 0
    (List.length (error_list worker_ledger));
  Alcotest.(check string) "worker gets CandleLedgerReady" "CandleLedgerReady"
    (worker_ledger |> member "data" |> member "candleLedger"
   |> member "__typename" |> to_string);
  let check_forbidden label caller query =
    let json = exec_ok ~config ~caller query in
    match error_list json with
    | err :: _ ->
        Alcotest.(check (option string))
          (label ^ " returns FORBIDDEN") (Some "FORBIDDEN") (extension_code err)
    | [] -> Alcotest.failf "%s: expected FORBIDDEN error" label
  in
  check_forbidden "worker on CanAdmin goalCandle" worker goal_q;
  check_forbidden "player on candleLedger" player ledger_q;
  check_forbidden "player on goalCandle" player goal_q;
  check_forbidden "narrowed worker on candleLedger" narrowed ledger_q;
  check_forbidden "narrowed worker on goalCandle" narrowed goal_q;
  (* Blank goalId returns Failed (no extensions). *)
  let blank_goal_q =
    Printf.sprintf
      {|{ goalCandle(goalId: "   ", expectedBasePath: %S, expectedMascRoot: %S) { __typename } }|}
      base_path masc_root
  in
  let blank_resp = exec_ok ~config blank_goal_q in
  match error_list blank_resp with
  | err :: _ ->
      Alcotest.(check (option string))
        "blank goalId has no extensions.code" None (extension_code err)
  | [] -> Alcotest.fail "blank goalId must return a GraphQL field error"

(* 2. Missing ledger returns CandleLedgerReady with MISSING state & OFF policy;
      corrupt JSONL returns CandleLedgerUnavailable. *)
let test_candle_ledger_missing_and_corrupt () =
  with_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let query =
    {|{
      candleLedger {
        __typename
        ... on CandleLedgerReady {
          ledgerState
          totalEvents
          balanceError
          policy {
            configuration
            disabledReason
            pricingMode
            halfLife { mode halfLifeHours halfLifeSec }
          }
          supply {
            issuedMilli
            burnedMilli
            circulatingMilli
            totalSupplyMilli
            activeKeepers
          }
          balances { keeper }
          diagnostics {
            unattributedCount
            backlogFencedCount
            zeroLinkedTasksGoals
            heldWindowsCount
            items { goalId }
          }
          recentEvents { seq }
        }
        ... on CandleLedgerUnavailable {
          reason
        }
      }
    }|}
  in
  let missing_json = exec_ok ~config query in
  Alcotest.(check int) "no errors on missing ledger" 0
    (List.length (error_list missing_json));
  let ready = missing_json |> member "data" |> member "candleLedger" in
  Alcotest.(check string) "typename" "CandleLedgerReady"
    (ready |> member "__typename" |> to_string);
  Alcotest.(check string) "ledgerState MISSING" "MISSING"
    (ready |> member "ledgerState" |> to_string);
  Alcotest.(check int) "totalEvents 0" 0
    (ready |> member "totalEvents" |> to_int);
  Alcotest.(check string) "policy.configuration OFF" "OFF"
    (ready |> member "policy" |> member "configuration" |> to_string);
  Alcotest.(check string) "policy.pricingMode OFF" "OFF"
    (ready |> member "policy" |> member "pricingMode" |> to_string);
  Alcotest.(check string) "policy.halfLife.mode OFF" "OFF"
    (ready |> member "policy" |> member "halfLife" |> member "mode"
   |> to_string);
  Alcotest.(check string) "supply.issuedMilli 0" "0"
    (ready |> member "supply" |> member "issuedMilli" |> to_string);
  Alcotest.(check int) "supply.activeKeepers 0" 0
    (ready |> member "supply" |> member "activeKeepers" |> to_int);
  (* Corrupt ledger file projects as CandleLedgerUnavailable. *)
  write_file (Candle_ledger.path ~base_path) "{not-valid-json\n";
  let corrupt_json = exec_ok ~config query in
  Alcotest.(check int) "corrupt ledger uses union, not field error" 0
    (List.length (error_list corrupt_json));
  let unavail = corrupt_json |> member "data" |> member "candleLedger" in
  Alcotest.(check string) "corrupt typename" "CandleLedgerUnavailable"
    (unavail |> member "__typename" |> to_string);
  Alcotest.(check bool) "corrupt reason non-empty" true
    (String.length (unavail |> member "reason" |> to_string) > 0)

(* 3. Full ledger projection: 64-bit decimal String! balances, purchase + equipment,
      gift transfer, diagnostics (unattributed + held window), keeper filter, limit. *)
let test_candle_ledger_populated_and_filters () =
  with_workspace @@ fun ~base_path ~config ->
  enable_candle ~base_path ~half_life_toml:"\"off\"";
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
    ; { Candle_event.at = candle_time "2026-09-29T06:06:00Z"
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
    ; { Candle_event.at = candle_time "2026-09-29T06:08:00Z"
      ; body =
          Candle_event.Snapshot
            { goal_id = "goal-held"
            ; request_id = "req-2"
            ; verification_run_id = "run-2"
            ; criterion_revision = "rev-2"
            ; passed_at = t_passed
            ; goal_created_at = t_goal_created
            ; due_date = None
            ; title = "Boundary tie goal"
            ; measure = Goal_measure_fixture.done_when "done"
            ; procedure = "tests"
            ; linked_task_ids = [ "task-tie" ]
            }
      }
    ; { Candle_event.at = candle_time "2026-09-29T06:09:00Z"
      ; body =
          Candle_event.Payout_owed
            { goal_id = "goal-held"
            ; request_id = "req-2"
            ; verification_run_id = "run-2"
            ; passed_at = t_passed
            ; confirmed_at = t_confirmed
            }
      }
    ; { Candle_event.at = candle_time "2026-09-29T06:10:00Z"
      ; body =
          Candle_event.Candidate_window_held
            { goal_id = "goal-held"
            ; request_id = "req-2"
            ; verification_run_id = "run-2"
            ; passed_at = t_passed
            ; confirmed_at = t_confirmed
            ; tasks =
                [ ( "task-tie"
                  , Candle_event.Found
                      { title = "Boundary tie task"
                      ; assignee = Some "alpha"
                      ; status = Candle_event.Done { completed_at = t_confirmed }
                      } )
                ]
            ; task_keepers = [ ("task-tie", Candle_event.Keeper_name "alpha") ]
            }
      }
    ];
  let open Yojson.Safe.Util in
  let full_q =
    {|{
      betaWallet: candleLedger(keeper: "beta", limit: 1) {
        ... on CandleLedgerReady { generatedAtUnix totalEvents balances { keeper } }
      }
      candleLedger(limit: 50) {
        __typename
        ... on CandleLedgerReady {
          generatedAtUnix
          ledgerState
          totalEvents
          balanceError
          policy { configuration pricingMode halfLife { mode } }
          supply {
            issuedMilli
            burnedMilli
            circulatingMilli
            totalSupplyMilli
            activeKeepers
          }
          balances {
            keeper
            balanceMilli
            lastEventUnix
            decayedMilli
            ownedItems
            equipped { face neck head hand base back }
          }
          diagnostics {
            unattributedCount
            backlogFencedCount
            zeroLinkedTasksGoals
            heldWindowsCount
            items {
              goalId
              title
              kind
              reason
              observation
              linkedTaskCount
              candidateTaskCount
              candidateKeeperCount
              diagnosticHint
            }
          }
          recentEvents {
            seq
            atUnix
            kind
            goalId
            keeper
            fromKeeper
            toKeeper
            item
            amountMilli
            unattributedReason
            observation
          }
        }
      }
    }|}
  in
  let resp = exec_ok ~config ~reads_keeper:(Fun.const true) full_q in
  Alcotest.(check int) "no errors on populated ledger" 0
    (List.length (error_list resp));
  let ready = resp |> member "data" |> member "candleLedger" in
  Alcotest.(check string) "ledgerState PRESENT" "PRESENT"
    (ready |> member "ledgerState" |> to_string);
  let scoped = resp |> member "data" |> member "betaWallet" in
  Alcotest.(check (float 0.)) "aliases share the ledger observation time"
    (ready |> member "generatedAtUnix" |> to_float)
    (scoped |> member "generatedAtUnix" |> to_float);
  Alcotest.(check int) "limits and filters preserve the ledger count"
    (ready |> member "totalEvents" |> to_int) (scoped |> member "totalEvents" |> to_int);
  Alcotest.(check (list string)) "only the scoped alias filters balances" [ "beta" ]
    (scoped |> member "balances" |> to_list |> List.map (fun row -> member "keeper" row |> to_string));
  Alcotest.(check int) "totalEvents 11" 11
    (ready |> member "totalEvents" |> to_int);
  Alcotest.(check string) "policy ENABLED" "ENABLED"
    (ready |> member "policy" |> member "configuration" |> to_string);
  Alcotest.(check string) "pricing FIXED" "FIXED"
    (ready |> member "policy" |> member "pricingMode" |> to_string);
  (* 64-bit decimal String! precision check (> 2^31 - 1). *)
  Alcotest.(check string) "issuedMilli preserves 64-bit decimal"
    "5000000000"
    (ready |> member "supply" |> member "issuedMilli" |> to_string);
  Alcotest.(check string) "burnedMilli 500" "500"
    (ready |> member "supply" |> member "burnedMilli" |> to_string);
  Alcotest.(check string) "circulatingMilli 4999999500" "4999999500"
    (ready |> member "supply" |> member "circulatingMilli" |> to_string);
  Alcotest.(check int) "activeKeepers 2" 2
    (ready |> member "supply" |> member "activeKeepers" |> to_int);
  let balances = ready |> member "balances" |> to_list in
  Alcotest.(check int) "2 balance rows" 2 (List.length balances);
  let alpha = List.nth balances 0 in
  let beta = List.nth balances 1 in
  Alcotest.(check string) "alpha sorted first" "alpha"
    (alpha |> member "keeper" |> to_string);
  Alcotest.(check string) "alpha balanceMilli" "4999998500"
    (alpha |> member "balanceMilli" |> to_string);
  Alcotest.(check (list string)) "alpha owns purchased item" [ item_id ]
    (alpha |> member "ownedItems" |> to_list |> List.map to_string);
  Alcotest.(check string) "beta sorted second" "beta"
    (beta |> member "keeper" |> to_string);
  let transfer_at =
    ready |> member "recentEvents" |> to_list
    |> List.find (fun event -> member "kind" event = `String "GIFTED")
    |> member "atUnix" |> to_float
  in
  List.iter
    (fun row ->
       Alcotest.(check (float 0.)) "wallet retains the recorded transfer time" transfer_at
         (member "lastEventUnix" row |> to_float))
    [alpha; beta];
  Alcotest.(check string) "beta balanceMilli" "1000"
    (beta |> member "balanceMilli" |> to_string);
  (* Diagnostics parity *)
  let diag = ready |> member "diagnostics" in
  Alcotest.(check int) "unattributedCount 1" 1
    (diag |> member "unattributedCount" |> to_int);
  Alcotest.(check int) "backlogFencedCount 1" 1
    (diag |> member "backlogFencedCount" |> to_int);
  Alcotest.(check int) "zeroLinkedTasksGoals 1" 1
    (diag |> member "zeroLinkedTasksGoals" |> to_int);
  Alcotest.(check int) "heldWindowsCount 1" 1
    (diag |> member "heldWindowsCount" |> to_int);
  let diag_items = diag |> member "items" |> to_list in
  Alcotest.(check int) "2 diagnostic items" 2 (List.length diag_items);
  Alcotest.(check string) "newest diag is CANDIDATE_WINDOW_HELD"
    "CANDIDATE_WINDOW_HELD"
    (List.nth diag_items 0 |> member "kind" |> to_string);
  Alcotest.(check string) "older diag is UNATTRIBUTED" "UNATTRIBUTED"
    (List.nth diag_items 1 |> member "kind" |> to_string);
  Alcotest.(check string) "older diag reason NO_CANDIDATES" "NO_CANDIDATES"
    (List.nth diag_items 1 |> member "reason" |> to_string);
  Alcotest.(check string) "older diag observation backlog_fenced"
    "backlog_fenced"
    (List.nth diag_items 1 |> member "observation" |> to_string);
  (* Keeper filter & limit clamp *)
  let filtered_q =
    {|{
      candleLedger(keeper: "beta", limit: 1) {
        ... on CandleLedgerReady {
          balances { keeper balanceMilli }
          recentEvents { seq kind toKeeper }
        }
      }
    }|}
  in
  let filtered =
    exec_ok ~config ~reads_keeper:(Fun.const true) filtered_q
    |> member "data" |> member "candleLedger"
  in
  let f_balances = filtered |> member "balances" |> to_list in
  Alcotest.(check int) "keeper filter narrows balances to beta" 1
    (List.length f_balances);
  Alcotest.(check string) "filtered balance keeper" "beta"
    (List.nth f_balances 0 |> member "keeper" |> to_string);
  let f_events = filtered |> member "recentEvents" |> to_list in
  Alcotest.(check int) "limit: 1 caps recentEvents" 1 (List.length f_events);
  Alcotest.(check string) "most recent beta event is GIFTED" "GIFTED"
    (List.nth f_events 0 |> member "kind" |> to_string);
  (* Per-Goal Candle observation queries against the same ledger *)
  let masc_root = Workspace.masc_dir config in
  let goal_obs_q goal_id =
    Printf.sprintf
      {|{
        goalCandle(goalId: %S, expectedBasePath: %S, expectedMascRoot: %S) {
          __typename
          ... on GoalCandleObserved {
            goalId
            configuration
            executionState
            executionReason
            observationJson
            ledger {
              state
              unavailableReason
              payout {
                state
                requestId
                verificationRunId
                snapshot
                stage
                origin
                unattributedReason
                issues {
                  state
                  entries { kind taskId boundary completedAt }
                }
              }
            }
          }
          ... on GoalCandleWorkspaceMismatch { message }
          ... on GoalCandleInvalidWorkspace { message }
        }
      }|}
      goal_id base_path masc_root
  in
  (* goal-unattr -> UNATTRIBUTED / NO_CANDIDATES + observationJson *)
  let unattr_resp =
    exec_ok ~config (goal_obs_q "goal-unattr")
    |> member "data" |> member "goalCandle"
  in
  Alcotest.(check string) "goal-unattr typename" "GoalCandleObserved"
    (unattr_resp |> member "__typename" |> to_string);
  Alcotest.(check string) "goal-unattr config ENABLED" "ENABLED"
    (unattr_resp |> member "configuration" |> to_string);
  Alcotest.(check string) "goal-unattr executionState NOT_OBSERVED"
    "NOT_OBSERVED"
    (unattr_resp |> member "executionState" |> to_string);
  Alcotest.(check string) "goal-unattr ledger OBSERVED" "OBSERVED"
    (unattr_resp |> member "ledger" |> member "state" |> to_string);
  let unattr_payout = unattr_resp |> member "ledger" |> member "payout" in
  Alcotest.(check string) "goal-unattr payout UNATTRIBUTED" "UNATTRIBUTED"
    (unattr_payout |> member "state" |> to_string);
  Alcotest.(check string) "goal-unattr reason NO_CANDIDATES" "NO_CANDIDATES"
    (unattr_payout |> member "unattributedReason" |> to_string);
  let obs_json_str = unattr_resp |> member "observationJson" |> to_string in
  let observation = Yojson.Safe.from_string obs_json_str in
  Alcotest.(check string) "observationJson names the Goal" "goal-unattr"
    (observation |> member "goal_id" |> to_string);
  Alcotest.(check string) "observationJson holds the same payout state" "unattributed"
    (observation |> member "ledger" |> member "payout" |> member "state" |> to_string);
  (* goal-held -> HELD / STORED / SAME_SECOND on HUMAN_CONFIRMED *)
  let held_resp =
    exec_ok ~config (goal_obs_q "goal-held")
    |> member "data" |> member "goalCandle"
  in
  let held_payout = held_resp |> member "ledger" |> member "payout" in
  Alcotest.(check string) "goal-held payout HELD" "HELD"
    (held_payout |> member "state" |> to_string);
  Alcotest.(check string) "goal-held origin STORED" "STORED"
    (held_payout |> member "origin" |> to_string);
  Alcotest.(check string) "goal-held issues state COMPLETE" "COMPLETE"
    (held_payout |> member "issues" |> member "state" |> to_string);
  let held_entries =
    held_payout |> member "issues" |> member "entries" |> to_list
  in
  Alcotest.(check int) "1 window issue entry" 1 (List.length held_entries);
  Alcotest.(check string) "issue kind SAME_SECOND" "SAME_SECOND"
    (List.nth held_entries 0 |> member "kind" |> to_string);
  Alcotest.(check string) "issue taskId task-tie" "task-tie"
    (List.nth held_entries 0 |> member "taskId" |> to_string);
  Alcotest.(check string) "issue boundary HUMAN_CONFIRMED" "HUMAN_CONFIRMED"
    (List.nth held_entries 0 |> member "boundary" |> to_string);
  (* goal-none -> NO_RECORDED_OBLIGATION *)
  let none_resp =
    exec_ok ~config (goal_obs_q "goal-none")
    |> member "data" |> member "goalCandle"
  in
  Alcotest.(check string) "goal-none payout NO_RECORDED_OBLIGATION"
    "NO_RECORDED_OBLIGATION"
    (none_resp |> member "ledger" |> member "payout" |> member "state"
   |> to_string)

(* 3a. The giver wrote the reason of a gift to the receiver. Who gave what to
       whom is the ledger's, and stays for every reader. *)
let test_gift_reason_goes_to_a_reader_of_either_keeper () =
  with_workspace @@ fun ~base_path ~config ->
  enable_candle ~base_path ~half_life_toml:"\"off\"";
  let reason = "thanks for counting the herons" in
  let given =
    { Candle_event.at = candle_time "2026-09-29T06:03:00Z"
    ; body =
        Candle_event.Gifted
          { from_keeper = "alpha"
          ; to_keeper = "beta"
          ; amount_milli = 1_000
          ; reason
          }
    }
  in
  append_events ~base_path
    [ { Candle_event.at = candle_time "2026-09-20T00:00:00Z"
      ; body = Candle_event.Half_life_set Candle_decay.Off
      }
    ; { Candle_event.at = candle_time "2026-09-29T06:01:00Z"
      ; body =
          Candle_event.Granted
            { keeper = "alpha"; amount_milli = 5_000; reason = "seed" }
      }
    ; given
    ];
  let read_as reads_keeper =
    exec_ok ~config ~caller:(make_worker_caller ()) ~reads_keeper
      {|{
        candleLedger {
          ... on CandleLedgerReady {
            recentEvents { kind fromKeeper toKeeper amountMilli reason }
          }
        }
      }|}
  in
  let open Yojson.Safe.Util in
  let gift_in answer =
    answer |> member "data" |> member "candleLedger" |> member "recentEvents"
    |> to_list
    |> List.find (fun event -> member "kind" event = `String "GIFTED")
  in
  List.iter
    (fun (reader, reads_keeper, expected) ->
      let answer = read_as reads_keeper in
      let gift = gift_in answer in
      Alcotest.(check (list (option string))) (reader ^ " sees the gift")
        [ Some "alpha"; Some "beta"; Some "1000"; expected ]
        (List.map
           (fun field -> gift |> member field |> to_string_option)
           [ "fromKeeper"; "toKeeper"; "amountMilli"; "reason" ]);
      Alcotest.(check bool) (reader ^ " finds the reason in the answer")
        (Option.is_some expected)
        (String_util.contains_substring (Yojson.Safe.to_string answer) reason))
    [ ("a reader of the giver", String.equal "alpha", Some reason)
    ; ("a reader of the receiver", String.equal "beta", Some reason)
    ; ("a reader of neither", String.equal "gamma", None)
    ];
  (* A ledger that holds the same gift twice does not add up, and everybody is
     told what is wrong with it. *)
  append_events ~base_path [ given ];
  let fault =
    exec_ok ~config ~caller:(make_worker_caller ()) ~reads_keeper:(Fun.const false)
      {|{ candleLedger { ... on CandleLedgerReady { balanceError } } }|}
    |> member "data" |> member "candleLedger" |> member "balanceError"
    |> to_string
  in
  Alcotest.(check bool) "what is wrong with the ledger does not quote the reason" false
    (String_util.contains_substring fault reason)

(* 4. GoalCandle workspace precondition arms: mismatch & invalid workspace,
      plus MISSING ledger observation. *)
let test_goal_candle_workspace_preconditions_and_missing () =
  with_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let masc_root = Workspace.masc_dir config in
  let run ~expected_base_path ~expected_masc_root =
    let q =
      Printf.sprintf
        {|{
          goalCandle(goalId: "goal-1", expectedBasePath: %S, expectedMascRoot: %S) {
            __typename
            ... on GoalCandleObserved {
              configuration
              ledger { state }
            }
            ... on GoalCandleWorkspaceMismatch { message }
            ... on GoalCandleInvalidWorkspace { message }
          }
        }|}
        expected_base_path expected_masc_root
    in
    exec_ok ~config q |> member "data" |> member "goalCandle"
  in
  let matched = run ~expected_base_path:base_path ~expected_masc_root:masc_root in
  Alcotest.(check string) "matched workspace observed" "GoalCandleObserved"
    (matched |> member "__typename" |> to_string);
  Alcotest.(check string) "missing ledger state" "MISSING"
    (matched |> member "ledger" |> member "state" |> to_string);
  let mismatch =
    run ~expected_base_path:"/definitely/other/workspace"
      ~expected_masc_root:"/definitely/other/workspace/.masc"
  in
  Alcotest.(check string) "mismatched workspace arm"
    "GoalCandleWorkspaceMismatch"
    (mismatch |> member "__typename" |> to_string);
  Alcotest.(check bool) "mismatch message non-empty" true
    (String.length (mismatch |> member "message" |> to_string) > 0);
  let invalid = run ~expected_base_path:"" ~expected_masc_root:"" in
  Alcotest.(check string) "invalid workspace arm" "GoalCandleInvalidWorkspace"
    (invalid |> member "__typename" |> to_string);
  Alcotest.(check bool) "invalid message non-empty" true
    (String.length (invalid |> member "message" |> to_string) > 0)

let () =
  let open Alcotest in
  run "Graphql_candle"
    [ ( "authz"
      , [ test_case "RBAC parity and FORBIDDEN vs Failed extensions" `Quick
            test_authz_and_error_extensions
        ] )
    ; ( "candleLedger"
      , [ test_case "missing ledger and corrupt JSONL union projection" `Quick
            test_candle_ledger_missing_and_corrupt
        ; test_case "populated ledger, 64-bit decimal strings, diagnostics, filters, and goalCandle parity"
            `Quick test_candle_ledger_populated_and_filters
        ; test_case "a gift's reason goes to a reader of the giver or the receiver"
            `Quick test_gift_reason_goes_to_a_reader_of_either_keeper
        ] )
    ; ( "goalCandle"
      , [ test_case "workspace preconditions and missing ledger observation"
            `Quick test_goal_candle_workspace_preconditions_and_missing
        ] )
    ]
