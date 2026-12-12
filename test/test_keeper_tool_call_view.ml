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

let test_an_absent_null_or_blank_optional_key_is_none () =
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

let test_a_row_it_cannot_read_is_refused_naming_the_key () =
  let named key fields =
    check bool key true (contains ~sub:key (refusal (`Assoc fields)))
  in
  named "tool" [ "ts", `Float 1.0 ];
  named "ts" [ "tool", `String "Read" ];
  named "duration_ms" (base @ [ "duration_ms", `String "slow" ]);
  named "batch_index" (base @ [ "batch_index", `Float 1.5 ]);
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
        ; test_case "an absent, null or blank optional key is none" `Quick
            test_an_absent_null_or_blank_optional_key_is_none
        ; test_case "refuses a row it cannot read, naming the key" `Quick
            test_a_row_it_cannot_read_is_refused_naming_the_key
        ] )
    ]
;;
