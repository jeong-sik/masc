open Alcotest
module View = Masc.Keeper_tool_call_view

let read json =
  match View.row_of_json json with
  | Ok row -> row
  | Error detail -> failf "row refused: %s" detail
;;

let refusal json =
  match View.row_of_json json with
  | Ok _ -> fail "the row was read; a refusal was expected"
  | Error detail -> detail
;;

let contains ~sub s =
  let n = String.length sub
  and m = String.length s in
  let rec at i = i + n <= m && (String.equal (String.sub s i n) sub || at (i + 1)) in
  at 0
;;

let outcome_name = function
  | View.Succeeded -> "succeeded"
  | View.Deferred -> "deferred"
  | View.Failed -> "failed"
  | View.Unsettled -> "unsettled"
  | View.Malformed -> "malformed"
;;

let failure_class_name = function
  | View.Dependency_unavailable -> "dependency_unavailable"
  | View.Policy_rejection -> "policy_rejection"
  | View.Runtime_failure -> "runtime_failure"
  | View.Workflow_rejection -> "workflow_rejection"
  | View.Operator_cancelled -> "operator_cancelled"
;;

let mode_name = function
  | View.Concurrent -> "concurrent"
  | View.Serial -> "serial"
;;

let base = [ "ts", `Float 1700.5; "tool", `String "Read" ]

let test_a_completed_row_reads_every_field () =
  let row =
    read
      (`Assoc
          (base
           @ [ "keeper", `String "alpha"
             ; "input", `Assoc [ "path", `String "a.ml" ]
             ; "output", `String "done"
             ; "duration_ms", `Float 12.5
             ; "disposition", `String "completed"
             ; "execution_id", `String "e1"
             ; "tool_use_id", `String "tu1"
             ; "turn_kind", `String "reactive"
             ; "execution_mode", `String "serial"
             ; "batch_index", `Int 1
             ; "batch_size", `Int 3
             ; "definition_source", `String "builtin"
             ; "result_bytes", `Int 4
             ; "truncated_to", `Int 2
             ; ( "file_target"
               , `Assoc
                   [ "path", `String "a.ml"
                   ; "lines", `Assoc [ "start_line", `Int 3; "end_line", `Int 9 ]
                   ] )
             ]))
  in
  check (float 0.0) "ts" 1700.5 row.ts;
  check string "tool" "Read" row.tool;
  check string "outcome" "succeeded" (outcome_name row.outcome);
  check (option string) "execution id" (Some "e1") row.execution_id;
  check (option string) "tool use id" (Some "tu1") row.tool_use_id;
  check (option string) "turn kind" (Some "reactive") row.turn_kind;
  check (option (float 0.0)) "duration" (Some 12.5) row.duration_ms;
  check
    (option string)
    "execution mode"
    (Some "serial")
    (Option.map mode_name row.execution_mode);
  check (option int) "batch index" (Some 1) row.batch_index;
  check (option int) "batch size" (Some 3) row.batch_size;
  check (option string) "definition source" (Some "builtin") row.definition_source;
  check string "input is the arguments as JSON text" {|{"path":"a.ml"}|} row.input_json;
  check string "a string output stays as it is" "done" row.output;
  check (option int) "result bytes" (Some 4) row.result_bytes;
  check (option int) "truncated to" (Some 2) row.truncated_to;
  (match row.file_target with
   | Some { path = "a.ml"; lines = Some { start_line = 3; end_line = 9 } } -> ()
   | Some _ | None -> fail "file target was not read")
;;

let test_a_failed_row_carries_its_class () =
  let row =
    read
      (`Assoc
          (base
           @ [ "disposition", `String "failed"
             ; "failure_class", `String "policy_rejection"
             ; "output", `Assoc [ "error", `String "denied" ]
             ]))
  in
  check string "outcome" "failed" (outcome_name row.outcome);
  check
    (option string)
    "failure class"
    (Some "policy_rejection")
    (Option.map failure_class_name row.failure_class);
  check string "a JSON output is carried as its text" {|{"error":"denied"}|} row.output;
  check string "no input is JSON null" "null" row.input_json
;;

let test_the_outcome_follows_disposition_then_wire_outcome () =
  let outcome fields = outcome_name (read (`Assoc (base @ fields))).outcome in
  check string "deferred" "deferred" (outcome [ "disposition", `String "deferred" ]);
  check
    string
    "wire outcome ok"
    "succeeded"
    (outcome [ "wire_outcome", `String "ok" ]);
  check
    string
    "wire outcome error"
    "failed"
    (outcome [ "wire_outcome", `String "error" ]);
  check
    string
    "wire outcome unknown"
    "unsettled"
    (outcome [ "wire_outcome", `String "unknown" ]);
  check string "neither" "unsettled" (outcome []);
  check
    string
    "disposition wins over wire outcome"
    "failed"
    (outcome [ "disposition", `String "failed"; "wire_outcome", `String "ok" ]);
  check
    string
    "a disposition no variant spells is malformed, and the row is still read"
    "malformed"
    (outcome [ "disposition", `String "halfway" ])
;;

let test_optional_fields () =
  let row =
    read
      (`Assoc
          (base
           @ [ "execution_id", `Null
             ; "tool_use_id", `String "  "
             ; "failure_class", `Null
             ]))
  in
  check (option string) "null" None row.execution_id;
  check (option string) "blank" None row.tool_use_id;
  check bool "null class" true (Option.is_none row.failure_class);
  check bool "absent mode" true (Option.is_none row.execution_mode);
  check bool "absent file target" true (Option.is_none row.file_target)
;;

let test_the_turn_and_the_input_digest () =
  let row =
    read
      (`Assoc
          (base
           @ [ "trace_id", `String "trace-1"
             ; "keeper_turn_id", `Int 7
             ; "input_fingerprint", `String "sha256:ab"
             ]))
  in
  check
    (option string)
    "the turn is the trace and its number"
    (Some (Ids.Turn_ref.to_string (Ids.Turn_ref.make ~trace_id:"trace-1" ~absolute_turn:7)))
    (Option.map Ids.Turn_ref.to_string row.turn_ref);
  check (option string) "the input digest" (Some "sha256:ab") row.input_fingerprint;
  let trace_only = read (`Assoc (base @ [ "trace_id", `String "trace-1" ])) in
  check bool "a trace with no turn number names no turn" true (Option.is_none trace_only.turn_ref);
  let turn_only = read (`Assoc (base @ [ "keeper_turn_id", `Int 7 ])) in
  check bool "a turn number with no trace names no turn" true (Option.is_none turn_only.turn_ref);
  let not_a_trace = read (`Assoc (base @ [ "trace_id", `String "a/b"; "keeper_turn_id", `Int 7 ])) in
  check bool "a trace that is not a trace id names no turn" true (Option.is_none not_a_trace.turn_ref)
;;

let test_the_record_kind () =
  let kind fields =
    match (read (`Assoc (base @ fields))).record_kind with
    | Masc.Keeper_tool_call_row.Tool_call -> "tool_call"
    | Masc.Keeper_tool_call_row.Lifecycle_event -> "lifecycle_event"
  in
  check string "no kind is a call" "tool_call" (kind []);
  check string "a lifecycle row" "lifecycle_event" (kind [ "record_kind", `String "lifecycle_event" ])
;;

let test_a_row_it_cannot_read_is_refused_naming_the_key () =
  let named key fields =
    check bool key true (contains ~sub:key (refusal (`Assoc fields)))
  in
  named "tool" [ "ts", `Float 1.0 ];
  named "ts" [ "tool", `String "Read" ];
  named "duration_ms" (base @ [ "duration_ms", `String "slow" ]);
  named "batch_index" (base @ [ "batch_index", `Float 1.5 ]);
  named "keeper_turn_id" (base @ [ "keeper_turn_id", `String "7" ]);
  named "input_fingerprint" (base @ [ "input_fingerprint", `Int 1 ]);
  named "record_kind" (base @ [ "record_kind", `String "mystery" ]);
  named "task_id" (base @ [ "task_id", `Int 1 ]);
  named "has_mcp_view" (base @ [ "has_mcp_view", `String "yes" ]);
  named "output" (base @ [ "output", `Assoc [ "_blob", `Assoc [ "sha256", `String "short" ] ] ]);
  named "failure_class" (base @ [ "failure_class", `String "mystery" ]);
  named "execution_mode" (base @ [ "execution_mode", `String "parallel" ]);
  named "file_target" (base @ [ "file_target", `String "a.ml" ]);
  named "file_target.path" (base @ [ "file_target", `Assoc [ "lines", `Null ] ]);
  named
    "end_line"
    (base
     @ [ ( "file_target"
         , `Assoc
             [ "path", `String "a.ml"; "lines", `Assoc [ "start_line", `Int 1 ] ] )
       ]);
  check bool "not an object" true (contains ~sub:"object" (refusal (`String "x")))
;;

let test_invalid_failure_class () =
  List.iter
    (fun value ->
      let detail = refusal (`Assoc (base @ [ "failure_class", value ])) in
      check bool "invalid failure_class" true (contains ~sub:"failure_class" detail))
    [ `String ""; `String " \t"; `Int 1 ]
;;

let test_file_range () =
  let entry start_line end_line =
    let lines = `Assoc [ "start_line", `Int start_line; "end_line", `Int end_line ] in
    `Assoc (base @ [ "file_target", `Assoc [ "path", `String "a.ml"; "lines", lines ] ])
  in
  check bool "zero line" true (contains ~sub:"start_line" (refusal (entry 0 1)));
  check bool "reversed range" true (contains ~sub:"end_line" (refusal (entry 9 3)));
  match (read (entry 1 1)).file_target with
  | Some { lines = Some { start_line = 1; end_line = 1 }; _ } -> ()
  | Some _ | None -> fail "the first line is a valid inclusive range"
;;

let test_indexed_reads () =
  let module Log = Masc.Keeper_tool_call_log in
  Eio_main.run @@ fun env ->
  let previous_fs = Fs_compat.get_fs_opt () in
  let base_path = Masc_test_deps.setup_test_workspace () in
  Fun.protect
    ~finally:(fun () ->
      Option.iter
        (fun ledger_dir -> Masc.Keeper_tool_call_index.forget_for_ledger ~ledger_dir)
        (Log.store_dir ());
      Log.reset_for_testing ();
      (match previous_fs with
       | Some fs -> Fs_compat.set_fs fs
       | None -> Fs_compat.clear_fs ());
      Masc_test_deps.cleanup_test_workspace base_path)
    (fun () ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      let config = Masc.Workspace.default_config base_path in
      let keeper_name = "alpha" in
      Log.init ~base_path ();
      let path =
        match Log.current_log_path () with
        | Some path -> path
        | None -> fail "no tool call ledger"
      in
      Fs_compat.mkdir_p (Filename.dirname path);
      let append id fields =
        let row = ("keeper", `String keeper_name) :: ("execution_id", `String id) :: base in
        let line = Yojson.Safe.to_string (`Assoc (row @ fields)) in
        Test_file_fixture.append_bytes path (line ^ "\n")
      in
      append "199" [];
      (match View.read_between ~config ~keeper_name ~from:1700.0 ~until:1701.0 ~limit:5 with
       | Ok window ->
         check (list (option string)) "the window's row" [ Some "199" ]
           (List.map (fun (row : View.row) -> row.execution_id) window.entries);
         check bool "a whole window" false window.truncated;
         check (option (float 0.0)) "the oldest row" (Some 1700.5) window.ledger_from
       | Error error -> fail (View.error_message error));
      append "bad" [ "failure_class", `String " " ];
      let lookup execution_ids =
        View.read_by_execution_ids ~config ~keeper_name ~execution_ids
      in
      (match lookup [] with
       | Ok [] -> ()
       | Ok _ -> fail "an empty lookup returned calls"
       | Error error -> fail (View.error_message error));
      let ids = List.init 200 string_of_int in
      (match lookup ids with
       | Ok [ row ] -> check (option string) "last requested ID" (Some "199") row.execution_id
       | Ok _ -> fail "expected just the matching call"
       | Error error -> fail (View.error_message error));
      List.iter
        (fun ids ->
          match lookup ids with
          | Error (View.Invalid_request _) -> ()
          | Error (View.Store_unavailable detail | View.Row_unreadable detail) -> fail detail
          | Ok _ -> fail "invalid execution IDs were accepted")
        [ "200" :: ids; [ "199"; "199" ]; [ " " ] ];
      let expect_bad_row = function
        | Error (View.Row_unreadable detail) ->
          check bool "identifies the row" true (contains ~sub:"execution_id bad" detail);
          check bool "identifies the field" true (contains ~sub:"failure_class" detail)
        | Error (View.Store_unavailable detail | View.Invalid_request detail) -> fail detail
        | Ok _ -> fail "invalid call was accepted or skipped"
      in
      expect_bad_row (lookup [ "199"; "bad" ]);
      (* A page shows calls, so it keeps the readable one and says what it left
         out. A read that is counted needs every row. *)
      (match View.read_page ~config ~keeper_name ~limit:2 with
       | Ok page ->
         check (list (option string)) "the readable call stays" [ Some "199" ]
           (List.map (fun (row : View.row) -> row.execution_id) page.rows);
         check int "both rows were looked at" 2 page.count;
         check string "the page has a hole" "coverage_gap" page.status.health;
         check bool "the hole names the row" true
           (contains ~sub:"execution_id bad" page.status.stale_reason);
         check bool "the hole names the field" true
           (contains ~sub:"failure_class" page.status.stale_reason)
       | Error error -> fail (View.error_message error));
      expect_bad_row
        (View.read_between ~config ~keeper_name ~from:1700.0 ~until:1701.0 ~limit:5);
      match View.read_between ~config ~keeper_name ~from:1701.0 ~until:1700.0 ~limit:5 with
      | Error (View.Invalid_request _) -> ()
      | Error (View.Store_unavailable detail | View.Row_unreadable detail) -> fail detail
      | Ok _ -> fail "a window that ends before it starts was read")
;;

let () =
  run
    "keeper_tool_call_view"
    [ ( "row_of_json"
      , [ test_case "reads every field of a completed row" `Quick
            test_a_completed_row_reads_every_field
        ; test_case "a failed row carries its class and a JSON output as text" `Quick
            test_a_failed_row_carries_its_class
        ; test_case "the outcome follows the disposition, then the wire outcome" `Quick
            test_the_outcome_follows_disposition_then_wire_outcome
        ; test_case "absent or null fields and blank optional text" `Quick
            test_optional_fields
        ; test_case "the turn is the trace and its number, the input its digest" `Quick
            test_the_turn_and_the_input_digest
        ; test_case "a row says what it records" `Quick test_the_record_kind
        ; test_case "refuses a row it cannot read, naming the key" `Quick
            test_a_row_it_cannot_read_is_refused_naming_the_key
        ; test_case "refuses blank or non-string failure classes" `Quick
            test_invalid_failure_class
        ; test_case "file ranges are one-based and inclusive" `Quick test_file_range
        ] )
    ; ( "indexed reads"
      , [ test_case "enforces ID limits and rejects unreadable rows in every read" `Quick
            test_indexed_reads
        ] )
    ]
;;
