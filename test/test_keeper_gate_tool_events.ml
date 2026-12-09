(** Tests for Keeper_gate_tool_events — tool rejection ring + approval queue. *)

module GM = Masc.Keeper_gate_tool_events
module P = Masc.Otel_metric_store

open Alcotest

let with_fresh f () =
  Eio_main.run (fun _env ->
    GM.reset_for_testing ();
    f ())

let now = 1_000_000.0

let inject ~tool ~reason ?(ts=now) () =
  GM.inject_for_testing ~tool_name:tool ~reason_code:reason ~ts

let test_empty_ring () =
  let counts = GM.tool_rejection_counts ~now_ts:now ~window_minutes:60 () in
  check int "empty ring → no counts" 0 (List.length counts)

let test_single_rejection () =
  inject ~tool:"bash" ~reason:"denied" ();
  let counts = GM.tool_rejection_counts ~now_ts:(now +. 1.0) ~window_minutes:60 () in
  check int "one rejection" 1 (List.length counts);
  let (tool, reason, count) = List.hd counts in
  check string "tool" "bash" tool;
  check string "reason" "denied" reason;
  check int "count" 1 count

let test_window_filter () =
  inject ~tool:"old_tool" ~reason:"r1" ~ts:(now -. 7200.0) ();
  inject ~tool:"new_tool" ~reason:"r1" ~ts:now ();
  let counts = GM.tool_rejection_counts ~now_ts:(now +. 1.0) ~window_minutes:1 () in
  check int "only recent in 1m window" 1 (List.length counts);
  let (tool, _, _) = List.hd counts in
  check string "recent tool" "new_tool" tool

let test_deterministic_sort () =
  inject ~tool:"zz_tool" ~reason:"r1" ();
  inject ~tool:"aa_tool" ~reason:"r1" ();
  inject ~tool:"aa_tool" ~reason:"r1" ();
  let counts = GM.tool_rejection_counts ~now_ts:(now +. 1.0) ~window_minutes:60 () in
  check int "two distinct pairs" 2 (List.length counts);
  let (first_tool, _, first_count) = List.hd counts in
  check string "higher count first" "aa_tool" first_tool;
  check int "aa_tool count" 2 first_count;
  let (second_tool, _, _) = List.nth counts 1 in
  check string "tie-break: tool asc" "zz_tool" second_tool

let test_ring_caps_oldest_event () =
  let max_ring_size = GM.max_ring_size_for_testing in
  inject ~tool:"bash" ~reason:"oldest" ();
  for _ = 1 to max_ring_size do
    inject ~tool:"bash" ~reason:"kept" ()
  done;
  check int "ring size remains capped" max_ring_size (GM.ring_size_for_testing ());
  let counts = GM.tool_rejection_counts ~now_ts:(now +. 1.0) ~window_minutes:60 () in
  check int "only kept reason remains" 1 (List.length counts);
  let (tool, reason, count) = List.hd counts in
  check string "tool" "bash" tool;
  check string "oldest reason pruned" "kept" reason;
  check int "kept count" max_ring_size count

let test_projection_shape () =
  inject ~tool:"bash" ~reason:"policy" ();
  let events =
    GM.of_pending_result_for_testing
      ~now_ts:(now +. 1.0)
      ~window_minutes:60
      (Ok [])
  in
  check bool "has rejections" true (events.tool_rejections <> []);
  (match events.approval_queue with
   | Ok queue -> check int "empty queue depth" 0 queue.depth
   | Error _ -> fail "an empty pending set must project as a readable queue");
  check int "window propagated" 60 events.window_minutes

let test_unavailable_queue_is_not_projected_as_empty () =
  let error : Masc.Keeper_approval_queue_result.storage_error =
    { path = "/tmp/masc-gate-metrics-unavailable"
    ; reason = "current snapshot requires reset"
    }
  in
  let events =
    GM.of_pending_result_for_testing
      ~now_ts:now
      ~window_minutes:60
      (Error error)
  in
  match events.approval_queue with
  | Error e ->
    check string "storage error is carried" "current snapshot requires reset"
      e.reason
  | Ok _ -> fail "an unreadable queue must not project as an empty one"

let test_record_failure_is_metric_visible () =
  let labels =
    [ ("callback", "dashboard_gate_tool_skipped_record") ]
  in
  let before =
    P.metric_value_or_zero
      Keeper_metrics.(to_string LifecycleCallbackFailures)
      ~labels
      ()
  in
  GM.record_tool_skipped_with_append_for_testing
    ~append:(fun () -> raise (Failure "synthetic ring failure"))
    ~tool_name:"bash"
    ~reason_code:"policy";
  let after =
    P.metric_value_or_zero
      Keeper_metrics.(to_string LifecycleCallbackFailures)
      ~labels
      ()
  in
  check (float 0.0001) "ring failure metric increments" (before +. 1.0) after;
  let counts = GM.tool_rejection_counts ~now_ts:now ~window_minutes:60 () in
  check int "failed append does not create a phantom event" 0 (List.length counts)

let () =
  run "Keeper_gate_tool_events" [
    "tool_rejection_counts", [
      test_case "empty ring" `Quick (with_fresh test_empty_ring);
      test_case "single rejection" `Quick (with_fresh test_single_rejection);
      test_case "window filter" `Quick (with_fresh test_window_filter);
      test_case "deterministic sort" `Quick (with_fresh test_deterministic_sort);
      test_case "ring caps oldest event" `Quick (with_fresh test_ring_caps_oldest_event);
    ];
    "projection", [
      test_case "projection shape" `Quick (with_fresh test_projection_shape);
      test_case
        "unavailable queue is not empty"
        `Quick
        (with_fresh test_unavailable_queue_is_not_projected_as_empty);
    ];
    "failure_visibility", [
      test_case "record failure increments metric" `Quick
        (with_fresh test_record_failure_is_metric_visible);
    ];
  ]
