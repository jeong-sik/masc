open Alcotest
open Masc

let usage ~input ~output : Keeper_usage_resolution.sample =
  { input_tokens = input
  ; output_tokens = output
  ; cache_creation_input_tokens = Some 0
  ; cache_read_input_tokens = Some 0
  ; cost_usd = None
  }
;;

let report
      ?(scope = Runtime_usage_scope.Conversation_cumulative)
      ?(conversation_id = "thread-1")
      ?(position = Keeper_usage_resolution.Fresh)
      ?(response_id = "turn-1")
      ?(official_turn = 1)
      ?(model = "gpt-fixture")
      count
  : Keeper_client_usage_report.t
  =
  { official_turn
  ; response_id
  ; model
  ; conversation_id
  ; position
  ; usage_scope = scope
  ; count
  ; vendor_total_tokens = None
  }
;;

let counted ~input ~output =
  Keeper_client_usage_report.Running_count
    { input_tokens = input
    ; output_tokens = output
    ; cache_creation_input_tokens = Some 0
    ; cache_read_input_tokens = Some 0
    ; cost_usd = None
    }

let started =
  Keeper_turn_spend.start_attempt
    Keeper_turn_spend.empty
    ~routing_run_id:"run-1"
    ~runtime_id:"codex"
    ~lane_attempt_index:0
;;

let observe_with_task task_id t r =
  match Keeper_turn_spend.observe_client_report ?task_id t r with
  | Ok t -> t
  | Error Keeper_turn_spend.No_attempt_started -> fail "a report found no attempt"
;;

let observe = observe_with_task None

let readings t =
  match Keeper_turn_spend.attempts t with
  | [ attempt ] -> attempt.readings
  | attempts -> failf "expected one attempt, got %d" (List.length attempts)
;;

let input_of (reading : Keeper_turn_spend.reading) =
  Option.map
    (fun (sample : Keeper_usage_resolution.sample) -> sample.input_tokens)
    reading.observation
;;

let position_of (reading : Keeper_turn_spend.reading) =
  match reading.basis with
  | Keeper_usage_resolution.Conversation_counter { position; runtime_id; _ } ->
    Some (runtime_id, Keeper_usage_resolution.position_to_string position)
  | Keeper_usage_resolution.Per_request
  | Keeper_usage_resolution.Turn_total
  | Keeper_usage_resolution.Unavailable -> None
;;

(* A frame repeats the running count; a newer frame moves it. Either way the
   conversation is one reading holding its newest count. *)
let test_a_conversations_frames_are_one_reading () =
  let t =
    List.fold_left
      observe
      started
      [ report (counted ~input:100 ~output:10)
      ; report (counted ~input:100 ~output:10)
      ; report ~official_turn:2 ~response_id:"turn-2" (counted ~input:250 ~output:30)
      ]
  in
  match readings t with
  | [ reading ] ->
    check int "first reading" 0 reading.reading_index;
    check (option int) "the newest count" (Some 250) (input_of reading);
    check string "the newest client turn" "turn-2" reading.response_id;
    check int "its ordinal" 2 reading.ordinal;
    check
      (option (pair string string))
      "keyed by the attempt's runtime"
      (Some ("codex", "fresh"))
      (position_of reading)
  | readings -> failf "expected one reading, got %d" (List.length readings)
;;

(* A shrink retry opens a new thread inside the same attempt, and may number
   its client turn 1 again. The two threads stay two readings. *)
let test_two_conversations_of_one_attempt_stay_apart () =
  let t =
    List.fold_left
      observe
      started
      [ report ~conversation_id:"thread-1" (counted ~input:100 ~output:10)
      ; report ~conversation_id:"thread-2" (counted ~input:40 ~output:4)
      ]
  in
  check
    (list (pair int (option int)))
    "one reading per thread, in the order seen"
    [ 0, Some 100; 1, Some 40 ]
    (List.map
       (fun (reading : Keeper_turn_spend.reading) -> reading.reading_index, input_of reading)
       (readings t))
;;

(* A fill replaces the thread's count after its last real one. That count
   stays the reading's; the thread's next count starts from zero and resumes
   from it as a reading of its own. *)
let test_a_fill_keeps_the_last_count_and_splits_what_follows () =
  let t =
    List.fold_left
      (fun spend (task_id, report) -> observe_with_task (Some task_id) spend report)
      started
      [ "task-042", report (counted ~input:100 ~output:10)
      ; "task-043", report Keeper_client_usage_report.Count_replaced
      ; "task-043", report (counted ~input:30 ~output:3)
      ]
  in
  match readings t with
  | [ before; after ] ->
    check (option int) "the count before the fill" (Some 100) (input_of before);
    check (option string) "the fill preserves the earlier count's Task"
      (Some "task-042") (Keeper_turn_spend.task_id before);
    check bool "the fill restarts the count" true
      (before.count_after = Keeper_turn_spend.Count_restarts_from_zero);
    check (option int) "the count after the fill" (Some 30) (input_of after);
    check (option string) "a resumed count carries its own Task"
      (Some "task-043") (Keeper_turn_spend.task_id after);
    check
      (option (pair string string))
      "what follows resumes from zero"
      (Some ("codex", "resumed"))
      (position_of after);
    check bool "and continues" true (after.count_after = Keeper_turn_spend.Count_continues)
  | readings -> failf "expected two readings, got %d" (List.length readings)
;;

let test_a_fill_before_any_count_counted_nothing () =
  let t =
    List.fold_left
      (observe_with_task (Some "task-042"))
      started
      [ report Keeper_client_usage_report.Count_replaced
      ; report Keeper_client_usage_report.Count_replaced
      ]
  in
  match readings t with
  | [ reading ] ->
    check (option int) "nothing counted" None (input_of reading);
    check (option string) "the marker does not assign spend to a Task"
      None (Keeper_turn_spend.task_id reading);
    check bool "the count restarts" true
      (reading.count_after = Keeper_turn_spend.Count_restarts_from_zero)
  | readings -> failf "expected one reading, got %d" (List.length readings)
;;

let test_a_turn_count_takes_its_task_after_an_empty_marker () =
  let report count = report ~scope:Runtime_usage_scope.Turn_total count in
  let t =
    observe_with_task (Some "task-042") started
      (report Keeper_client_usage_report.Count_replaced)
  in
  let t = observe_with_task (Some "task-043") t (report (counted ~input:30 ~output:3)) in
  match readings t with
  | [ reading ] ->
    check (option int) "the single count" (Some 30) (input_of reading);
    check (option string) "the first count supplies the Task"
      (Some "task-043") (Keeper_turn_spend.task_id reading)
  | readings -> failf "expected one reading, got %d" (List.length readings)
;;

(* A client-turn total is keyed by its client turn: a repeat of one result
   is one reading, and two results are two. *)
let test_client_turn_totals_are_keyed_by_their_turn () =
  let turn_total = report ~scope:Runtime_usage_scope.Turn_total in
  let t =
    List.fold_left
      observe
      started
      [ turn_total ~response_id:"uuid-1" (counted ~input:10 ~output:1)
      ; turn_total ~response_id:"uuid-1" (counted ~input:12 ~output:1)
      ; turn_total ~response_id:"uuid-2" (counted ~input:7 ~output:1)
      ]
  in
  check
    (list (pair string (option int)))
    "one reading per client turn"
    [ "uuid-1", Some 12; "uuid-2", Some 7 ]
    (List.map
       (fun (reading : Keeper_turn_spend.reading) -> reading.response_id, input_of reading)
       (readings t))
;;

let test_agent_core_responses_are_each_a_reading () =
  let observe_response t ~response_id ~ordinal usage =
    match
      Keeper_turn_spend.observe_agent_core_response
        t
        ~response_id
        ~ordinal
        ~model:"agent-core-fixture"
        usage
    with
    | Ok t -> t
    | Error Keeper_turn_spend.No_attempt_started -> fail "a response found no attempt"
  in
  let t = observe_response started ~response_id:"r-1" ~ordinal:1 (Some (usage ~input:5 ~output:1)) in
  let t = observe_response t ~response_id:"r-2" ~ordinal:2 None in
  check
    (list (pair int (option int)))
    "each response, with or without a count"
    [ 1, Some 5; 2, None ]
    (List.map
       (fun (reading : Keeper_turn_spend.reading) -> reading.ordinal, input_of reading)
       (readings t))
;;

(* Attempts keep their order and their own readings; a later attempt that
   resumes the same thread is its own reading. *)
let test_attempts_keep_their_own_readings () =
  let t = observe started (report (counted ~input:100 ~output:10)) in
  let t =
    Keeper_turn_spend.start_attempt
      t
      ~routing_run_id:"run-1"
      ~runtime_id:"antigravity"
      ~lane_attempt_index:1
  in
  let t = observe t (report ~position:Keeper_usage_resolution.Resumed (counted ~input:120 ~output:12)) in
  check
    (list (pair int (list (option int))))
    "each attempt, its readings"
    [ 0, [ Some 100 ]; 1, [ Some 120 ] ]
    (List.map
       (fun (attempt : Keeper_turn_spend.attempt) ->
          attempt.lane_attempt_index, List.map input_of attempt.readings)
       (Keeper_turn_spend.attempts t))
;;

let test_a_report_before_any_attempt_is_unplaced () =
  match
    Keeper_turn_spend.observe_client_report
      Keeper_turn_spend.empty
      (report (counted ~input:1 ~output:1))
  with
  | Error Keeper_turn_spend.No_attempt_started -> ()
  | Ok _ -> fail "a report was placed with no attempt"
;;

let delta_inputs (resolved : Keeper_turn_spend.resolved list) =
  List.map
    (fun (resolved : Keeper_turn_spend.resolved) ->
       ( Keeper_usage_resolution.status_to_string resolved.resolution.status
       , Option.map
           (fun (sample : Keeper_usage_resolution.sample) -> sample.input_tokens)
           resolved.resolution.delta ))
    resolved
;;

let cursor_input cursors =
  Keeper_usage_resolution.find_cursor cursors ~runtime_id:"codex" ~conversation_id:"thread-1"
  |> Option.map (fun (cursor : Keeper_usage_resolution.cursor) ->
    cursor.conversation_id, cursor.cumulative.input_tokens)
;;

let resolve ?cursor t =
  let cursor =
    Option.fold
      ~none:Keeper_usage_resolution.empty_cursors
      ~some:(Keeper_usage_resolution.set_cursor Keeper_usage_resolution.empty_cursors)
      cursor
  in
  Keeper_turn_spend.resolve ~cursor ~observed_at:0.0 (Keeper_turn_spend.attempts t)
;;

let second_attempt t =
  Keeper_turn_spend.start_attempt t ~routing_run_id:"run-1" ~runtime_id:"codex" ~lane_attempt_index:1
;;

(* A thread counted by two attempts is resolved in order: the second resumes
   from where the first left it, so the deltas add up to the last count. *)
let test_a_conversations_deltas_add_up_to_its_last_count () =
  let t = observe started (report (counted ~input:100 ~output:10)) in
  let t =
    observe
      (second_attempt t)
      (report ~position:Keeper_usage_resolution.Resumed (counted ~input:250 ~output:30))
  in
  let resolved, cursor = resolve t in
  check
    (list (pair string (option int)))
    "each attempt's delta"
    [ "exact_cost_unavailable", Some 100; "exact_cost_unavailable", Some 150 ]
    (delta_inputs resolved);
  check (option (pair string int)) "the cursor ends at the last count"
    (Some ("thread-1", 250)) (cursor_input cursor)
;;

let test_the_turn_resumes_from_the_cursor_it_started_with () =
  let cursor : Keeper_usage_resolution.cursor =
    { runtime_id = "codex"
    ; conversation_id = "thread-1"
    ; cumulative = usage ~input:40 ~output:4
    }
  in
  let t =
    observe started (report ~position:Keeper_usage_resolution.Resumed (counted ~input:100 ~output:10))
  in
  let resolved, _ = resolve ~cursor t in
  check
    (list (pair string (option int)))
    "the count less the cursor"
    [ "exact_cost_unavailable", Some 60 ]
    (delta_inputs resolved)
;;

(* A repeat of the count the thread already reached adds nothing, even when
   another attempt reports it. *)
let test_a_repeated_count_adds_nothing () =
  let t = observe started (report (counted ~input:100 ~output:10)) in
  let t =
    observe
      (second_attempt t)
      (report ~position:Keeper_usage_resolution.Resumed (counted ~input:100 ~output:10))
  in
  let resolved, _ = resolve t in
  check
    (list (pair string (option int)))
    "the repeat resolves to zero"
    [ "exact_cost_unavailable", Some 100; "exact_cost_unavailable", Some 0 ]
    (delta_inputs resolved)
;;

(* The fill's thread spent up to its last real count, and counted from zero
   after it. Nothing before the overflow is lost, and nothing is counted
   twice. *)
let test_a_fill_loses_nothing_before_it_and_restarts_after_it () =
  let cursor : Keeper_usage_resolution.cursor =
    { runtime_id = "codex"
    ; conversation_id = "thread-1"
    ; cumulative = usage ~input:40 ~output:4
    }
  in
  let t =
    List.fold_left
      observe
      started
      [ report ~position:Keeper_usage_resolution.Resumed (counted ~input:100 ~output:10)
      ; report ~position:Keeper_usage_resolution.Resumed Keeper_client_usage_report.Count_replaced
      ; report ~position:Keeper_usage_resolution.Resumed (counted ~input:30 ~output:3)
      ]
  in
  let resolved, cursor = resolve ~cursor t in
  check
    (list (pair string (option int)))
    "before the fill, then after it"
    [ "exact_cost_unavailable", Some 60; "exact_cost_unavailable", Some 30 ]
    (delta_inputs resolved);
  check (option (pair string int)) "the cursor is the count after the fill"
    (Some ("thread-1", 30)) (cursor_input cursor)
;;

let test_a_fill_that_ends_the_turn_leaves_the_cursor_at_zero () =
  let t =
    List.fold_left
      observe
      started
      [ report (counted ~input:100 ~output:10)
      ; report Keeper_client_usage_report.Count_replaced
      ]
  in
  let resolved, cursor = resolve t in
  check
    (list (pair string (option int)))
    "the count before the fill"
    [ "exact_cost_unavailable", Some 100 ]
    (delta_inputs resolved);
  check (option (pair string int)) "the next count starts from zero"
    (Some ("thread-1", 0)) (cursor_input cursor)
;;

(* A per-request or client-turn reading is its own spend and leaves the
   conversation cursor where it was. *)
let test_per_request_readings_leave_the_cursor_alone () =
  let t =
    match
      Keeper_turn_spend.observe_agent_core_response
        started
        ~response_id:"r-1"
        ~ordinal:1
        ~model:"agent-core-fixture"
        (Some { (usage ~input:5 ~output:1) with cost_usd = Some 0.01 })
    with
    | Ok t -> t
    | Error Keeper_turn_spend.No_attempt_started -> fail "a response found no attempt"
  in
  let resolved, cursor = resolve t in
  check
    (list (pair string (option int)))
    "the response's own count"
    [ "exact", Some 5 ]
    (delta_inputs resolved);
  check (option (pair string int)) "no cursor" None (cursor_input cursor)
;;

let test_a_response_without_usage_resolves_as_missing () =
  let t =
    match
      Keeper_turn_spend.observe_agent_core_response
        started
        ~response_id:"r-1"
        ~ordinal:1
        ~model:"agent-core-fixture"
        None
    with
    | Ok t -> t
    | Error Keeper_turn_spend.No_attempt_started -> fail "a response found no attempt"
  in
  let resolved, _ = resolve t in
  check
    (list (pair string (option int)))
    "no count, no delta"
    [ "usage_missing", None ]
    (delta_inputs resolved)
;;

let meta_fixture () =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String "spend-keeper"; "trace_id", `String "trace-spend" ])
  with
  | Ok meta -> meta
  | Error err -> failf "meta fixture: %s" err
;;

(* A failed turn's resolved readings join the running totals, and the cursor
   moves to where they left the conversation. *)
let test_a_failed_turns_spend_joins_the_totals () =
  let t = observe started (report (counted ~input:100 ~output:10)) in
  let t =
    match
      Keeper_turn_spend.observe_agent_core_response
        (second_attempt t)
        ~response_id:"r-1"
        ~ordinal:1
        ~model:"agent-core-fixture"
        (Some { (usage ~input:5 ~output:1) with cost_usd = Some 0.25 })
    with
    | Ok t -> t
    | Error Keeper_turn_spend.No_attempt_started -> fail "a response found no attempt"
  in
  let resolved, usage_cursor = resolve t in
  let meta = meta_fixture () in
  let before = meta.runtime.usage in
  let after =
    (Keeper_unified_metrics.with_attempt_spend meta ~resolved ~usage_cursor).runtime
  in
  check int "input" (before.total_input_tokens + 105) after.usage.total_input_tokens;
  check int "output" (before.total_output_tokens + 11) after.usage.total_output_tokens;
  let cost = Result.get_ok (Keeper_turn_spend.cost_coverage ~resolved (Keeper_turn_spend.attempts t)) in
  let cumulative = Result.get_ok (Keeper_cost_coverage.add before.total_cost_usd cost) in
  check (float 1e-9) "cost" (before.total_cost_usd.known_cost_usd +. 0.25) cumulative.known_cost_usd;
  check int "losing unpriced reading retained" 1 cost.unpriced_readings;
  check int "winner priced reading retained" 1 cost.priced_readings;
  check int "turns are the failure's to count" before.total_turns after.usage.total_turns;
  check (option (pair string int)) "the cursor" (Some ("thread-1", 100))
    (cursor_input after.usage_cursor)
;;

let with_temp_dir f =
  let dir = Filename.temp_file "masc-turn-spend-" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  Fun.protect
    ~finally:(fun () -> ignore (Sys.command ("rm -rf " ^ Filename.quote dir)))
    (fun () -> f dir)
;;

(* A shrink retry opens a second thread inside one attempt and numbers its
   client turn 1 again. Each reading still gets its own row, under its own
   key, so neither is dropped as a conflict. *)
let test_attempt_rows_decode_under_distinct_keys () =
  with_temp_dir (fun masc_root ->
    let t =
      List.fold_left
        observe
        started
        [ report ~conversation_id:"thread-1" (counted ~input:100 ~output:10)
        ; report ~conversation_id:"thread-2" (counted ~input:40 ~output:4)
        ]
    in
    let resolved, _ = resolve t in
    (match
       Keeper_turn_spend_ledger.write
         ~masc_root
         ~agent_name:"spend-keeper"
         ~trace_id:"trace-spend"
         ~keeper_turn_id:7
         resolved
     with
     | Ok () -> ()
     | Error (_ : Keeper_hooks_agent_core.append_failure) -> fail "resolved rows not written");
    let jsons = Dated_jsonl.read_recent (Cost_ledger.store_of_masc_root masc_root) 10 in
    let rows =
      List.map
        (fun json ->
           match Cost_ledger.of_json json with
           | Ok row -> row
           | Error error -> failf "cost row: %s" (Cost_ledger.decode_error_to_string error))
        jsons
    in
    let readings =
      List.sort compare
        (List.map
           (fun (row : Cost_ledger.t) ->
              match row.usage_projection, row.usage with
              | ( Cost_ledger.Resolved_attempt_delta { lane_attempt_index; reading_index; _ }
                , Cost_ledger.Usage_reported { input_tokens; _ } ) ->
                lane_attempt_index, reading_index, input_tokens
              | Cost_ledger.Resolved_attempt_delta _, (Cost_ledger.Usage_missing | Usage_partial _) ->
                fail "a resolved reading was written as missing"
              | (Cost_ledger.Raw_observation _ | Cost_ledger.Resolved_delta), _ ->
                fail "an attempt reading was written as another projection")
           rows)
    in
    check
      (list (triple int int int))
      "one row per reading"
      [ 0, 0, 100; 0, 1, 40 ]
      readings;
    let keys = List.filter_map Cost_ledger.inference_key rows in
    check int "each row has its own key" 2
      (List.length (List.sort_uniq Cost_ledger.compare_inference_key keys));
    List.iter
      (fun json ->
         check string "the row keeps how it resolved" "exact_cost_unavailable"
           (Yojson.Safe.Util.(json |> member "resolution_status" |> to_string)))
      jsons)
;;

(* A reading's row writes the cache counts its delta carries (#47538). A
   count the client did not report is null, not a reported zero; a reported
   zero is 0. A resumed thread's delta is a count only when the cursor
   reported it too: the cursor's cache write was reported, so the write
   delta is a count, and its cache read was not, so the read delta is null.
   On the next reading the client omits the earlier cache counts. The
   observed input and cost still reach the ledger. *)
let test_attempt_rows_keep_an_unreported_cache_count_unreported () =
  with_temp_dir (fun masc_root ->
    let cache_counted ~input ~creation ~read ~cost =
      Keeper_client_usage_report.Running_count
        { input_tokens = input
        ; output_tokens = 1
        ; cache_creation_input_tokens = creation
        ; cache_read_input_tokens = read
        ; cost_usd = cost
        }
    in
    let cursor : Keeper_usage_resolution.cursor =
      { runtime_id = "codex"
      ; conversation_id = "thread-resumed"
      ; cumulative =
          { input_tokens = 40
          ; output_tokens = 1
          ; cache_creation_input_tokens = Some 5
          ; cache_read_input_tokens = None
          ; cost_usd = Some 1.0
          }
      }
    in
    let t =
      List.fold_left
        observe
        started
        [ report
            ~conversation_id:"thread-unreported"
            (cache_counted ~input:100 ~creation:None ~read:(Some 30) ~cost:None)
        ; report
            ~conversation_id:"thread-zero"
            (cache_counted ~input:20 ~creation:(Some 0) ~read:(Some 0) ~cost:None)
        ; report
            ~conversation_id:"thread-resumed"
            ~position:Keeper_usage_resolution.Resumed
            (cache_counted ~input:100 ~creation:(Some 12) ~read:(Some 9) ~cost:(Some 1.5))
        ]
    in
    let t =
      observe (second_attempt t)
        (report
           ~conversation_id:"thread-resumed"
           ~position:Keeper_usage_resolution.Resumed
           ~response_id:"turn-2" ~official_turn:2
           (cache_counted ~input:140 ~creation:None ~read:None ~cost:(Some 2.0)))
    in
    let resolved, _ = resolve ~cursor t in
    (match
       Keeper_turn_spend_ledger.write
         ~masc_root
         ~agent_name:"spend-keeper"
         ~trace_id:"trace-spend"
         ~keeper_turn_id:7
         resolved
     with
     | Ok () -> ()
     | Error (_ : Keeper_hooks_agent_core.append_failure) -> fail "resolved rows not written");
    let row_of json =
      let field name = Yojson.Safe.to_string (Yojson.Safe.Util.member name json) in
      match Cost_ledger.of_json json with
      | Ok
          { usage_projection = Cost_ledger.Resolved_attempt_delta { lane_attempt_index; reading_index; _ }
          ; usage = Cost_ledger.Usage_reported { input_tokens; cost_usd; _ }
          ; _
          } ->
        ( (lane_attempt_index, reading_index), input_tokens
        , field "cache_creation_tokens", field "cache_read_tokens", cost_usd )
      | Ok _ -> fail "a reading was not written as its resolved, reported delta"
      | Error error -> failf "cost row: %s" (Cost_ledger.decode_error_to_string error)
    in
    let rows =
      List.sort
        compare
        (List.map row_of (Dated_jsonl.read_recent (Cost_ledger.store_of_masc_root masc_root) 10))
    in
    check
      (list (pair (pair (pair int int) int) (pair string string)))
      "each row's input, cache write and cache read"
      [ ((0, 0), 100), ("null", "30"); ((0, 1), 20), ("0", "0");
        ((0, 2), 60), ("7", "null"); ((1, 0), 40), ("null", "null") ]
      (List.map (fun (index, input, creation, read, _) -> (index, input), (creation, read)) rows);
    check (list (float 1e-9)) "resolved cost remains chargeable when cache counts disappear"
      [ 0.0; 0.0; 0.5; 0.5 ]
      (List.map (fun (_, _, _, _, cost_usd) -> cost_usd) rows))
;;

let with_owned_keeper f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir (fun dir ->
    Eio.Switch.run
    @@ fun sw ->
    let config = Workspace_core.default_config dir in
    ignore (Workspace_core.init config ~agent_name:(Some "test"));
    (match
       Keeper_owner_registry.install_from_store
         ~sw
         ~operation_runner:None
         config
     with
     | Ok _ -> ()
     | Error error ->
       fail
         ("owner inventory install failed: "
          ^ Keeper_owner_registry.install_error_to_string error));
    let meta =
      match
        Keeper_owner_registry.create_meta ~base_path:config.Workspace.base_path (meta_fixture ())
      with
      | Ok (Some meta) -> meta
      | Ok None -> fail "owner create did not persist keeper meta"
      | Error error -> fail (Keeper_owner_registry.command_error_to_string error)
    in
    f config meta)
;;

let spend_rows config =
  (* Include the first settlement even when a series of raw reports and
     retries has pushed it out of the most recent rows. *)
  let store = Cost_ledger.store_of_masc_root
      (Common.masc_dir_from_base_path ~base_path:config.Workspace.base_path) in
  let rows = ref [] in
  let add = function
    | Dated_jsonl.Malformed_json _ -> fail "malformed fixture ledger row"
    | Dated_jsonl.Parsed json ->
      (match Cost_ledger.of_json json with
       | Ok row -> rows := row :: !rows
       | Error error -> failf "cost row: %s" (Cost_ledger.decode_error_to_string error))
  in
  match Dated_jsonl.iter_all_entries_result store add with
  | Ok () -> List.rev !rows
  | Error error -> fail (Dated_jsonl.read_error_to_string error)
;;

let row_turn (row : Cost_ledger.t) =
  match row.source with
  | Cost_ledger.Auto_trajectory identity -> Some identity.keeper_turn_id
  | Cost_ledger.Manual_cli -> None
;;

(* A turn that ends outside the success path counts itself and its spend in
   one commit, and its rows carry the id the next turn will not reuse. *)
let test_an_ended_turn_counts_itself_and_its_spend () =
  with_owned_keeper (fun config meta ->
    let t = observe started (report (counted ~input:100 ~output:10)) in
    let keeper_turn_id = meta.runtime.usage.total_turns + 1 in
    match
      Keeper_turn_spend_commit.commit
        ~config
        ~keeper_turn_id
        ~before:meta
        ~attempt_spend:(Keeper_turn_spend.attempts t)
        ~settled_start:None
        (Keeper_turn_spend_commit.count_turn meta)
    with
    | Error error -> fail (Keeper_turn_spend_commit.error_to_string error)
    | Ok committed ->
      let stored =
        match Keeper_meta_store.read_meta config meta.name with
        | Ok (Some stored) -> stored
        | Ok None -> fail "the committed meta is gone"
        | Error detail -> fail detail
      in
      List.iter
        (fun (label, (after : Keeper_meta_contract.keeper_meta)) ->
           check int (label ^ ": the turn is counted") keeper_turn_id
             after.runtime.usage.total_turns;
           check int (label ^ ": input")
             (meta.runtime.usage.total_input_tokens + 100)
             after.runtime.usage.total_input_tokens;
           check int (label ^ ": missing price is durable")
             (meta.runtime.usage.total_cost_usd.unpriced_readings + 1)
             after.runtime.usage.total_cost_usd.unpriced_readings;
           check (option (pair string int)) (label ^ ": the cursor")
             (Some ("thread-1", 100))
             (cursor_input after.runtime.usage_cursor))
        [ "returned", committed; "stored", stored ];
      check (list (option int)) "one row under the turn's id" [ Some keeper_turn_id ]
        (List.map row_turn (spend_rows config)))
;;

(* A Keeper the Owner registry does not hold. *)
let unowned_meta () =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String "unowned-keeper"; "trace_id", `String "trace-unowned" ])
  with
  | Ok meta -> meta
  | Error err -> failf "meta fixture: %s" err
;;

(* A commit the Owner refuses leaves the cursor where it was, so the rows
   stay unwritten: the next turn resolves the same readings again. *)
let test_a_refused_commit_writes_no_rows () =
  with_owned_keeper (fun config _meta ->
    let unowned = unowned_meta () in
    let t = observe started (report (counted ~input:100 ~output:10)) in
    (match
       Keeper_turn_spend_commit.commit
         ~config
         ~keeper_turn_id:1
         ~before:unowned
         ~attempt_spend:(Keeper_turn_spend.attempts t)
         ~settled_start:None
         (Keeper_turn_spend_commit.count_turn unowned)
     with
     | Ok _ -> fail "a Keeper without an Owner committed"
     | Error (Keeper_turn_spend_commit.Commit_rejected _) -> ()
     | Error (Keeper_turn_spend_commit.Cost_observation_rejected error) ->
       fail (Keeper_cost_coverage.error_to_string error)
     | Error (Keeper_turn_spend_commit.Invalid_publication detail) -> fail detail
     | Error Keeper_turn_spend_commit.Keeper_removed ->
       fail "an unknown Keeper read as removed");
    check int "no rows" 0 (List.length (spend_rows config)))
;;

let created_at = "2020-01-01T00:00:00Z"

let start_execution config (meta : Keeper_meta_contract.keeper_meta) =
  Keeper_unsettled_spend.settle_before_execution
    ~cursor:meta.runtime.usage_cursor
    ~masc_root:(Common.masc_dir_from_base_path ~base_path:config.Workspace.base_path)
    ~agent_name:meta.name
    ~created_at
;;

(* The raw row an execution that did not commit leaves: reading the ledger
   before the next execution settles it. *)
let leave_raw_row config (meta : Keeper_meta_contract.keeper_meta) =
  let usage : Keeper_usage_resolution.sample option =
    Some { input_tokens = 50; output_tokens = 5; cache_creation_input_tokens = Some 0
         ; cache_read_input_tokens = Some 0; cost_usd = None }
  in
  match
    Keeper_hooks_agent_core.emit_cost_event
      ~masc_root:(Common.masc_dir_from_base_path ~base_path:config.Workspace.base_path)
      ~agent_name:meta.name
      ~task_id:None
      ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
      ~keeper_turn_id:(meta.runtime.usage.total_turns + 2)
      ~agent_core_turn_ordinal:1
      ~model:"fixture-model"
      ~usage
      ~usage_projection:(Cost_ledger.Raw_observation Runtime_usage_scope.Per_request)
      ~spend_observation:
        (Keeper_spend_observation.Agent_core_response
           { response_id = ""
           ; ordinal = 1
           ; model = "fixture-model"
           ; usage
           })
      ~runtime_attempt:("run-left", "fixture.runtime", 0)
      ()
  with
  | Ok () -> ()
  | Error (_ : Keeper_hooks_agent_core.append_failure) -> fail "the raw row was not written"
;;

let resolved_rows config =
  List.filter
    (fun (row : Cost_ledger.t) ->
       match row.usage_projection with
       | Cost_ledger.Raw_observation _ -> false
       | Cost_ledger.Resolved_delta | Cost_ledger.Resolved_attempt_delta _ -> true)
    (spend_rows config)
;;

let commit_ended_turn config (meta : Keeper_meta_contract.keeper_meta) settled_start =
  let t = observe started (report (counted ~input:100 ~output:10)) in
  match
    Keeper_turn_spend_commit.commit
      ~config
      ~keeper_turn_id:(meta.runtime.usage.total_turns + 1)
      ~before:meta
      ~attempt_spend:(Keeper_turn_spend.attempts t)
      ~settled_start
      (Keeper_turn_spend_commit.count_turn meta)
  with
  | Ok (_ : Keeper_meta_contract.keeper_meta) -> ()
  | Error error -> fail (Keeper_turn_spend_commit.error_to_string error)
;;

(* A commit that holds and writes every row hands the turn's start back, so
   the Keeper's next execution does not read the ledger. *)
let test_a_commit_that_writes_every_row_hands_the_start_back () =
  with_owned_keeper (fun config meta ->
    commit_ended_turn config meta (start_execution config meta);
    leave_raw_row config meta;
    ignore (start_execution config meta : Keeper_unsettled_spend.settled_start option);
    check int "the ledger was not read" 1 (List.length (resolved_rows config)))
;;

(* Rows the ledger did not take keep the start, so the next execution reads
   the ledger and settles what the raw rows hold. *)
let test_a_commit_whose_rows_are_not_written_keeps_the_start () =
  with_owned_keeper (fun config meta ->
    let settled_start = start_execution config meta in
    Dated_jsonl.set_append_guard (fun (_ : unit -> unit) -> ());
    Fun.protect
      ~finally:(fun () -> Dated_jsonl.set_append_guard (fun append -> append ()))
      (fun () -> commit_ended_turn config meta settled_start);
    check int "no resolved row landed" 0 (List.length (resolved_rows config));
    leave_raw_row config meta;
    ignore (start_execution config meta : Keeper_unsettled_spend.settled_start option);
    check int "the next execution settled the raw row" 1 (List.length (resolved_rows config)))
;;

(* A commit the Owner refuses writes no row, so it keeps the start and the
   next execution reads the ledger. *)
let test_a_refused_commit_keeps_the_start () =
  with_owned_keeper (fun config _meta ->
    let unowned = unowned_meta () in
    let settled_start = start_execution config unowned in
    let t = observe started (report (counted ~input:100 ~output:10)) in
    (match
       Keeper_turn_spend_commit.commit
         ~config
         ~keeper_turn_id:1
         ~before:unowned
         ~attempt_spend:(Keeper_turn_spend.attempts t)
         ~settled_start
         (Keeper_turn_spend_commit.count_turn unowned)
     with
     | Error (Keeper_turn_spend_commit.Commit_rejected _) -> ()
     | Ok _
     | Error (Keeper_turn_spend_commit.Cost_observation_rejected _ | Keeper_turn_spend_commit.Invalid_publication _ | Keeper_turn_spend_commit.Keeper_removed) ->
       fail "a Keeper without an Owner was not refused");
    leave_raw_row config unowned;
    ignore (start_execution config unowned : Keeper_unsettled_spend.settled_start option);
    check int "the next execution settled the raw row" 1 (List.length (resolved_rows config)))
;;

(* A counter belongs to a session, a cost row to its original attempt.
   Losing the task or using the live turn id would make the same total
   look right under the wrong work. *)
let counter_report ~turn ~session ~position input =
  let sample = { (usage ~input ~output:(input / 10)) with
                 cache_read_input_tokens = Some (input / 2) } in
  report ~conversation_id:session ~position ~response_id:("resp-" ^ string_of_int turn)
    (Keeper_client_usage_report.Running_count sample)
;;

let raw_counter config (meta : Keeper_meta_contract.keeper_meta) ~turn ~run r =
  let module Report = Keeper_client_usage_report in
  let usage = match r.Report.count with
    | Running_count sample -> Some sample
    | Count_replaced -> None
  in
  match Keeper_hooks_agent_core.emit_cost_event
    ~masc_root:(Common.masc_dir_from_base_path ~base_path:config.Workspace.base_path)
    ~agent_name:meta.name ~task_id:(Some "task-from-cut")
    ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
    ~keeper_turn_id:turn ~agent_core_turn_ordinal:r.official_turn ~model:r.model
    ~usage ~usage_projection:(Cost_ledger.Raw_observation r.usage_scope)
    ~response_id:r.response_id ~conversation:(r.conversation_id, r.position)
    ~spend_observation:(Keeper_spend_observation.Client_report r)
    ~runtime_attempt:(run, "codex", 0) ()
  with
  | Ok () -> ()
  | Error _ -> fail "raw counter did not land"
;;

let finish_counter config meta ~turn ~run ~start r =
  let attempt = Keeper_turn_spend.start_attempt Keeper_turn_spend.empty
      ~routing_run_id:run ~runtime_id:"codex" ~lane_attempt_index:0 in
  match Keeper_turn_spend_commit.commit ~config ~keeper_turn_id:turn
          ~before:meta ~attempt_spend:(Keeper_turn_spend.attempts (observe attempt r))
          ~settled_start:start (Keeper_turn_spend_commit.count_turn meta) with
  | Error error -> fail (Keeper_turn_spend_commit.error_to_string error)
  | Ok committed -> committed
;;

let stored_meta config (meta : Keeper_meta_contract.keeper_meta) =
  match Keeper_meta_store.read_meta config meta.name with
  | Ok (Some saved) -> saved
  | Ok None -> fail "missing committed keeper"
  | Error why -> fail why
;;

let check_counter_ledger config expected =
  let spends = List.map (fun (row : Cost_ledger.t) ->
    match row.source, row.usage_projection, row.usage with
    | Auto_trajectory id, Resolved_attempt_delta a, Usage_reported u ->
       id.keeper_turn_id, (a.routing_run_id, u.input_tokens)
    | (Manual_cli | Auto_trajectory _),
      (Raw_observation _ | Resolved_delta | Resolved_attempt_delta _),
      (Usage_reported _ | Usage_missing | Usage_partial _) ->
       fail "unexpected recovered row") (resolved_rows config)
    |> List.sort compare
  in
  check (list (pair int (pair string int))) "spend under original run and turn" expected spends
;;

let test_cancelled_counter ~resume () =
  with_owned_keeper (fun config meta ->
    let seed = counter_report ~turn:1 ~session:"old" ~position:Fresh 100 in
    let before = finish_counter config meta ~turn:1 ~run:"seed"
        ~start:(start_execution config meta) seed in
    let cut turn run amounts =
      ignore (start_execution config before : Keeper_unsettled_spend.settled_start option);
      List.iter (fun amount -> raw_counter config before ~turn ~run
        (counter_report ~turn ~session:"old" ~position:Resumed amount)) amounts
    in
    cut 2 "cut-a" [100; 160; 160; 200];
    cut 3 "cut-b" [220; 240];
    let current = if resume
      then counter_report ~turn:4 ~session:"old" ~position:Resumed 270
      else counter_report ~turn:4 ~session:"new" ~position:Fresh 30 in
    let after = finish_counter config before ~turn:4 ~run:"live"
        ~start:(start_execution config before) current in
    let after = stored_meta config after in
    check int "both cancelled increases and active spend, once"
      (meta.runtime.usage.total_input_tokens + 270) after.runtime.usage.total_input_tokens;
    check int "output conserved"
      (meta.runtime.usage.total_output_tokens + 27) after.runtime.usage.total_output_tokens;
    check int "no synthetic completed turns"
      (meta.runtime.usage.total_turns + 2) after.runtime.usage.total_turns;
    check int "each unpriced reading covered once"
      (meta.runtime.usage.total_cost_usd.unpriced_readings + 4)
      after.runtime.usage.total_cost_usd.unpriced_readings;
    let expected = [1, ("seed", 100); 2, ("cut-a", 100); 3, ("cut-b", 40); 4, ("live", 30)] in
    check_counter_ledger config expected;
    let tasks = resolved_rows config |> List.filter_map (fun (r : Cost_ledger.t) -> r.task_id) in
    check (list string) "original tasks" ["task-from-cut"; "task-from-cut"] tasks;
    (* Even after another conversation won, the old one cannot charge
       the two cancelled increases again. *)
    let next = counter_report ~turn:5 ~session:"old" ~position:Resumed 300 in
    let final = finish_counter config after ~turn:5 ~run:"again"
        ~start:(start_execution config after) next in
    let rest = if resume then 30 else 60 in
    check_counter_ledger config (expected @ [5, ("again", rest)]);
    check int "resumed from the last paid position"
      (after.runtime.usage.total_input_tokens + rest) final.runtime.usage.total_input_tokens)
;;

let test_retry_beside_a_newer_cut () =
  with_owned_keeper (fun config meta ->
    let first = counter_report ~turn:1 ~session:"old" ~position:Fresh 120 in
    let start = start_execution config meta in
    raw_counter config meta ~turn:1 ~run:"first" first;
    Dated_jsonl.set_append_guard (fun _ -> ());
    let stored =
      Fun.protect ~finally:(fun () -> Dated_jsonl.set_append_guard (fun append -> append ()))
        (fun () ->
           let posted = finish_counter config meta ~turn:1 ~run:"first" ~start first in
           let stored = stored_meta config posted in
           ignore (start_execution config stored : Keeper_unsettled_spend.settled_start option);
           stored)
    in
    check_counter_ledger config [];
    let cut = counter_report ~turn:2 ~session:"old" ~position:Resumed 180 in
    raw_counter config stored ~turn:2 ~run:"second" cut;
    (* A process that would have written the old row before the new
       commit now stops. No resolved row can hide the newer cut. *)
    ignore (start_execution config stored : Keeper_unsettled_spend.settled_start option);
    check_counter_ledger config [];
    let start = start_execution config stored in
    let third = counter_report ~turn:3 ~session:"new" ~position:Fresh 30 in
    let done_ = finish_counter config stored ~turn:3 ~run:"third" ~start third in
    check_counter_ledger config [1, ("first", 120); 2, ("second", 60); 3, ("third", 30)];
    check int "the failed append and its retry were accounted once"
      (meta.runtime.usage.total_input_tokens + 210) done_.runtime.usage.total_input_tokens;
    let receipts = Keeper_usage_resolution.publications done_.runtime.usage_cursor in
    check int "only the latest batch is kept" 3 (List.length receipts);
    let unreadable cursor =
      let invalid = { done_ with runtime = { done_.runtime with usage_cursor = cursor } } in
      Result.is_error (Keeper_meta_json.current_write_json invalid)
    in
    let with_rows = Keeper_usage_resolution.with_publications done_.runtime.usage_cursor in
    let receipt = List.hd receipts in
    check bool "a repeated inference identity cannot be republished twice" true
      (unreadable (with_rows (receipt :: receipts)));
    let foreign = match receipt.payload with
      | `Assoc fields ->
        `Assoc (("agent", `String "another-keeper") :: List.remove_assoc "agent" fields)
        |> Keeper_spend_publication.of_json |> Result.get_ok
      | _ -> fail "expected an object"
    in
    check bool "a Keeper cannot republish someone else's row" true
      (unreadable (with_rows [foreign])))
;;

let test_interrupted_publication ~allow_last () =
  with_owned_keeper (fun config meta ->
    let first = counter_report ~turn:1 ~session:"old" ~position:Fresh 120 in
    raw_counter config meta ~turn:1 ~run:"cancelled" first;
    let start = start_execution config meta in
    let next = counter_report ~turn:2 ~session:"old" ~position:Resumed 160 in
    raw_counter config meta ~turn:2 ~run:"live" next;
    let left = ref true in
    Dated_jsonl.set_append_guard (fun append ->
      if !left then left := false else if allow_last then append ());
    let committed =
      Fun.protect ~finally:(fun () -> Dated_jsonl.set_append_guard (fun append -> append ()))
        (fun () -> finish_counter config meta ~turn:2 ~run:"live" ~start next)
    in
    let stored = stored_meta config committed in
    check_counter_ledger config (if allow_last then [2, ("live", 40)] else []);
    let expected = [1, ("cancelled", 120); 2, ("live", 40)] in
    let rec restart = function
      | 0 -> ()
      | remaining ->
        ignore (start_execution config stored : Keeper_unsettled_spend.settled_start option);
        check_counter_ledger config expected;
        restart (remaining - 1)
    in
    restart 2;
    let next = counter_report ~turn:3 ~session:"old" ~position:Resumed 170 in
    let final = finish_counter config stored ~turn:3 ~run:"later"
        ~start:(start_execution config stored) next in
    check_counter_ledger config (expected @ [3, ("later", 10)]);
    check int "republication never reapplies spend"
      (meta.runtime.usage.total_input_tokens + 170) final.runtime.usage.total_input_tokens)
;;

let resolve_turn t =
  Keeper_turn_spend.resolve_turn ~cursor:Keeper_usage_resolution.empty_cursors
    ~observed_at:0.0 (Keeper_turn_spend.attempts t)
;;

let reading_name (resolved : Keeper_turn_spend.resolved) =
  Printf.sprintf "%d/%d" resolved.lane_attempt_index resolved.reading.reading_index
;;

(* The winner's reading is the turn's; the attempt that lost to it is spend
   beside it. *)
let test_the_last_attempts_last_reading_is_the_turns () =
  let t = observe started (report ~conversation_id:"thread-1" (counted ~input:100 ~output:10)) in
  let t = observe (second_attempt t) (report ~conversation_id:"thread-9" (counted ~input:50 ~output:5)) in
  let resolution = resolve_turn t in
  check (option string) "the winner's reading" (Some "1/0")
    (Option.map reading_name resolution.turn_reading);
  check (list string) "the lost attempt's" [ "0/0" ]
    (List.map reading_name resolution.other_readings)
;;

(* A shrink retry's first thread is spend beside the thread the turn ended
   on. *)
let test_an_earlier_thread_of_the_winner_is_beside_the_turn () =
  let t =
    List.fold_left
      observe
      started
      [ report ~conversation_id:"thread-1" (counted ~input:100 ~output:10)
      ; report ~conversation_id:"thread-2" (counted ~input:40 ~output:4)
      ]
  in
  let resolution = resolve_turn t in
  check (option string) "the thread the turn ended on" (Some "0/1")
    (Option.map reading_name resolution.turn_reading);
  check (list string) "the earlier thread" [ "0/0" ]
    (List.map reading_name resolution.other_readings)
;;

(* An attempt between two others that counted nothing leaves no reading and
   moves nothing: the winner is still the last attempt's last reading. *)
let test_an_empty_attempt_in_between_changes_nothing () =
  let t = observe started (report ~conversation_id:"thread-1" (counted ~input:100 ~output:10)) in
  let t = second_attempt t in
  let t =
    observe
      (Keeper_turn_spend.start_attempt t ~routing_run_id:"run-1" ~runtime_id:"codex" ~lane_attempt_index:2)
      (report ~conversation_id:"thread-3" (counted ~input:30 ~output:3))
  in
  let resolution = resolve_turn t in
  check (option string) "the last attempt's reading" (Some "2/0")
    (Option.map reading_name resolution.turn_reading);
  check (list string) "the first attempt's" [ "0/0" ]
    (List.map reading_name resolution.other_readings)
;;

let test_a_winner_that_read_nothing_has_no_turn_reading () =
  let t = observe started (report (counted ~input:100 ~output:10)) in
  let resolution = resolve_turn (second_attempt t) in
  check (option string) "no turn reading" None (Option.map reading_name resolution.turn_reading);
  check (list string) "the earlier attempt still counts" [ "0/0" ]
    (List.map reading_name resolution.other_readings)
;;

let () =
  run
    "Keeper_turn_spend"
    [ ( "readings"
      , [ test_case "a conversation's frames are one reading" `Quick
            test_a_conversations_frames_are_one_reading
        ; test_case "two conversations of one attempt stay apart" `Quick
            test_two_conversations_of_one_attempt_stay_apart
        ; test_case "a fill keeps the last count and splits what follows" `Quick
            test_a_fill_keeps_the_last_count_and_splits_what_follows
        ; test_case "a fill before any count counted nothing" `Quick
            test_a_fill_before_any_count_counted_nothing
        ; test_case "a client-turn count takes its Task after an empty marker" `Quick
            test_a_turn_count_takes_its_task_after_an_empty_marker
        ; test_case "client-turn totals are keyed by their turn" `Quick
            test_client_turn_totals_are_keyed_by_their_turn
        ; test_case "Agent Core responses are each a reading" `Quick
            test_agent_core_responses_are_each_a_reading
        ; test_case "attempts keep their own readings" `Quick
            test_attempts_keep_their_own_readings
        ; test_case "a report before any attempt is unplaced" `Quick
            test_a_report_before_any_attempt_is_unplaced
        ] )
    ; ( "resolve"
      , [ test_case "a conversation's deltas add up to its last count" `Quick
            test_a_conversations_deltas_add_up_to_its_last_count
        ; test_case "the turn resumes from the cursor it started with" `Quick
            test_the_turn_resumes_from_the_cursor_it_started_with
        ; test_case "a repeated count adds nothing" `Quick test_a_repeated_count_adds_nothing
        ; test_case "a fill loses nothing before it and restarts after it" `Quick
            test_a_fill_loses_nothing_before_it_and_restarts_after_it
        ; test_case "a fill that ends the turn leaves the cursor at zero" `Quick
            test_a_fill_that_ends_the_turn_leaves_the_cursor_at_zero
        ; test_case "per-request readings leave the cursor alone" `Quick
            test_per_request_readings_leave_the_cursor_alone
        ; test_case "a response without usage resolves as missing" `Quick
            test_a_response_without_usage_resolves_as_missing
        ] )
    ; ( "successful turn"
      , [ test_case "the last attempt's last reading is the turn's" `Quick
            test_the_last_attempts_last_reading_is_the_turns
        ; test_case "an earlier thread of the winner is beside the turn" `Quick
            test_an_earlier_thread_of_the_winner_is_beside_the_turn
        ; test_case "a winner that read nothing has no turn reading" `Quick
            test_a_winner_that_read_nothing_has_no_turn_reading
        ; test_case "an empty attempt in between changes nothing" `Quick
            test_an_empty_attempt_in_between_changes_nothing
        ] )
    ; ( "interrupted counters"
      , [ test_case "missing publication and a newer cut survive another restart" `Quick
            test_retry_beside_a_newer_cut
        ; test_case "session switches and later resumes" `Quick (test_cancelled_counter ~resume:false)
        ; test_case "same session continues after two cuts" `Quick (test_cancelled_counter ~resume:true)
        ; test_case "commit before any row landed" `Quick (test_interrupted_publication ~allow_last:false)
        ; test_case "a later row landed before restart" `Quick (test_interrupted_publication ~allow_last:true)
        ] )
    ; ( "failed turn"
      , [ test_case "a failed turn's spend joins the totals" `Quick
            test_a_failed_turns_spend_joins_the_totals
        ; test_case "attempt rows decode under distinct keys" `Quick
            test_attempt_rows_decode_under_distinct_keys
        ; test_case "attempt rows keep an unreported cache count unreported" `Quick
            test_attempt_rows_keep_an_unreported_cache_count_unreported
        ; test_case "an ended turn counts itself and its spend" `Quick
            test_an_ended_turn_counts_itself_and_its_spend
        ; test_case "a refused commit writes no rows" `Quick
            test_a_refused_commit_writes_no_rows
        ; test_case "a commit that writes every row hands the start back" `Quick
            test_a_commit_that_writes_every_row_hands_the_start_back
        ; test_case "a commit whose rows are not written keeps the start" `Quick
            test_a_commit_whose_rows_are_not_written_keeps_the_start
        ; test_case "a commit the Owner refuses keeps the start" `Quick
            test_a_refused_commit_keeps_the_start
        ] )
    ]
;;
