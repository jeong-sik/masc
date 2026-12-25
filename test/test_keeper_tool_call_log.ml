(** Tests for Keeper_tool_call_log — truncation, redaction, and read_recent. *)

let () =
  Alcotest.run "keeper_tool_call_log"
    (List.concat
       [ Test_keeper_tool_call_log_rows.suites
       ; Test_keeper_tool_call_log_evidence.suites
       ; Test_keeper_tool_call_log_aggregate.suites
       ; Test_keeper_tool_call_log_index.suites
       ; Test_keeper_tool_call_log_append.suites
       ])
