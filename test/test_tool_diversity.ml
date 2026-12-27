(** Test_tool_diversity — the gauge of allowed tools a Keeper barely calls. *)

open Alcotest

let test_stats_of_registry () =
  let entries : (string * Keeper_types.tool_call_entry) list = [
    ( "tool_a"
    , { count = 50; successes = 45; deferred = 0; failures = 5; last_used_at = 0.0 } );
    ( "tool_b"
    , { count = 10; successes = 10; deferred = 0; failures = 0; last_used_at = 0.0 } );
  ] in
  let stats = Masc.Keeper_tool_diversity.stats_of_registry_entries entries in
  check int "two stats" 2 (List.length stats);
  let first = List.hd stats in
  check string "first name" "tool_a" first.name;
  check int "first count" 50 first.count

let test_underused_tool_metrics_record_aggregate_count () =
  let keeper_name = "test-underused-tool-metrics" in
  let available_tools = [ "masc_board_post"; "masc_web_search" ] in
  let stats =
    [
      {
        Masc.Keeper_tool_diversity.name = "masc_board_post";
        count = 100;
      };
    ]
  in
  Masc.Keeper_tool_diversity.record_underused_tool_metrics ~keeper_name
    ~available_tools stats;
  check (float 0.001) "one underused allowed tool" 1.0
    (Masc.Otel_metric_store.metric_value_or_zero
       Keeper_metrics.(to_string ToolUnderusedAllowedCount)
       ~labels:[ ("keeper", keeper_name) ]
       ())

(* ── Test registration ──────────────────────────────────── *)

let () =
  run "Masc.Keeper_tool_diversity"
    [
      ( "unit",
        [
          test_case "stats_of_registry" `Quick test_stats_of_registry;
          test_case "underused tool metrics record aggregate count" `Quick
            test_underused_tool_metrics_record_aggregate_count;
        ] );
    ]
