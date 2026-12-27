(** Tests for Keeper_gate_tool_events — tool rejection ring + approval queue. *)

module GM = Masc.Keeper_gate_tool_events
module P = Masc.Otel_metric_store

open Alcotest

let with_fresh f () =
  Eio_main.run (fun _env ->
    GM.reset_for_testing ();
    f ())

let now = 1_000_000.0
let base_path = "/tmp/gate-events-test"

let inject ~tool ~reason ?(ts=now) () =
  GM.inject_for_testing ~base_path ~tool_name:tool ~reason_code:reason ~ts

let test_empty_ring () =
  let counts = GM.tool_rejection_counts ~base_path ~now_ts:now ~window_minutes:60 () in
  check int "empty ring → no counts" 0 (List.length counts)

let test_single_rejection () =
  inject ~tool:"bash" ~reason:"denied" ();
  let counts = GM.tool_rejection_counts ~base_path ~now_ts:(now +. 1.0) ~window_minutes:60 () in
  check int "one rejection" 1 (List.length counts);
  let (tool, reason, count) = List.hd counts in
  check string "tool" "bash" tool;
  check string "reason" "denied" reason;
  check int "count" 1 count

let test_window_filter () =
  inject ~tool:"old_tool" ~reason:"r1" ~ts:(now -. 7200.0) ();
  inject ~tool:"new_tool" ~reason:"r1" ~ts:now ();
  let counts = GM.tool_rejection_counts ~base_path ~now_ts:(now +. 1.0) ~window_minutes:1 () in
  check int "only recent in 1m window" 1 (List.length counts);
  let (tool, _, _) = List.hd counts in
  check string "recent tool" "new_tool" tool

let test_deterministic_sort () =
  inject ~tool:"zz_tool" ~reason:"r1" ();
  inject ~tool:"aa_tool" ~reason:"r1" ();
  inject ~tool:"aa_tool" ~reason:"r1" ();
  let counts = GM.tool_rejection_counts ~base_path ~now_ts:(now +. 1.0) ~window_minutes:60 () in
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
  let counts = GM.tool_rejection_counts ~base_path ~now_ts:(now +. 1.0) ~window_minutes:60 () in
  check int "only kept reason remains" 1 (List.length counts);
  let (tool, reason, count) = List.hd counts in
  check string "tool" "bash" tool;
  check string "oldest reason pruned" "kept" reason;
  check int "kept count" max_ring_size count

let test_projection_shape () =
  inject ~tool:"bash" ~reason:"policy" ();
  let events =
    GM.of_pending_result_for_testing ~base_path
      ~now_ts:(now +. 1.0)
      ~window_minutes:60
      (Ok [])
  in
  check bool "has rejections" true (events.tool_rejections <> []);
  (match events.approval_queue with
   | Ok queue -> check int "empty queue depth" 0 queue.depth
   | Error _ -> fail "an empty pending set must project as a readable queue");
  check int "window propagated" 60 events.window_minutes

let test_rejection_counts_filter_by_keeper_and_unattributed () =
  let record = Masc.Keeper_keepalive_signal.record_tool_skipped in
  record ~base_path ~keeper_name:(Some "keeper-a") ~tool_name:"bash" ~reason_code:"denied";
  record ~base_path ~keeper_name:(Some "keeper-b") ~tool_name:"bash" ~reason_code:"denied";
  record ~base_path ~keeper_name:None ~tool_name:"curl" ~reason_code:"policy";
  record ~base_path:"/tmp/other-station" ~keeper_name:(Some "keeper-a") ~tool_name:"bash" ~reason_code:"denied";
  record ~base_path:"/tmp/other-station" ~keeper_name:None ~tool_name:"curl" ~reason_code:"policy";
  let now_ts = Unix.gettimeofday () in
  let non_admin =
    GM.tool_rejection_counts ~base_path ~reads_keeper:(String.equal "keeper-a")
      ~include_unattributed:false ~now_ts ~window_minutes:60 ()
  in
  check (list (triple string string int))
    "non-admin sees only admitted keeper rejections"
    [ ("bash", "denied", 1) ]
    non_admin;
  let admin_scoped =
    GM.tool_rejection_counts ~base_path ~reads_keeper:(String.equal "keeper-a")
      ~include_unattributed:true ~now_ts ~window_minutes:60 ()
  in
  check (list (triple string string int))
    "admin sees admitted keeper and unattributed rejections, not hidden keepers"
    [ ("bash", "denied", 1); ("curl", "policy", 1) ]
    admin_scoped;
  let full =
    GM.tool_rejection_counts ~base_path ~reads_keeper:(Fun.const true)
      ~include_unattributed:true ~now_ts ~window_minutes:60 ()
  in
  check (list (triple string string int))
    "full admin sees every rejection"
    [ ("bash", "denied", 2); ("curl", "policy", 1) ]
    full

let pending_fixture ~id ~keeper_name ~requested_at :
    Keeper_approval_queue_rules_types.pending_approval =
  { Keeper_approval_queue_rules_types.id
  ; keeper_name
  ; tool_name = "bash"
  ; input_hash = "hash-" ^ id
  ; input = `Assoc []
  ; sequence = 1
  ; requested_at
  ; turn_id = None
  ; origin = Keeper_approval_origin.unavailable
  ; request_context = None
  ; observation = None
  ; cable_handover = None
  ; task_id = None
  ; goal_id = None
  ; continuation_channel = Keeper_continuation_channel.unrouted "gate-events test"
  ; audit_base_path = base_path
  ; summary_status = Keeper_approval_queue_rules_types.Summary_not_requested
  ; exact_attempt = Keeper_approval_queue_rules_types.Exact_unbound
  ; summary_attempt_disposition = Keeper_approval_queue_rules_types.Summary_attempt_ready
  }

let test_pending_summary_filters_by_reads_keeper () =
  let p_a = pending_fixture ~id:"p-a" ~keeper_name:"keeper-a" ~requested_at:(now -. 10.0) in
  let p_b = pending_fixture ~id:"p-b" ~keeper_name:"keeper-b" ~requested_at:(now -. 120.0) in
  let scoped =
    GM.of_pending_result_for_testing ~base_path
      ~reads_keeper:(String.equal "keeper-a")
      ~include_unattributed:false
      ~now_ts:now ~window_minutes:60 (Ok [ p_a; p_b ])
  in
  (match scoped.approval_queue with
   | Ok q ->
       check int "scoped depth excludes hidden keeper" 1 q.depth;
       check (option (float 0.001)) "scoped oldest_pending_sec" (Some 10.0)
         q.oldest_pending_sec;
       check (option (float 0.001)) "scoped p50_wait_sec" (Some 10.0) q.p50_wait_sec;
       check (option (float 0.001)) "scoped p95_wait_sec" (Some 10.0) q.p95_wait_sec
   | Error _ -> fail "expected readable approval queue");
  let empty =
    GM.of_pending_result_for_testing ~base_path
      ~reads_keeper:(Fun.const false)
      ~include_unattributed:false
      ~now_ts:now ~window_minutes:60 (Ok [ p_a; p_b ])
  in
  match empty.approval_queue with
  | Ok q ->
      check int "hidden-all depth is zero" 0 q.depth;
      check (option (float 0.001)) "hidden-all oldest_pending_sec is None" None
        q.oldest_pending_sec;
      check (option (float 0.001)) "hidden-all p50_wait_sec is None" None q.p50_wait_sec;
      check (option (float 0.001)) "hidden-all p95_wait_sec is None" None q.p95_wait_sec
  | Error _ -> fail "expected readable empty approval queue"

let test_unavailable_queue_is_not_projected_as_empty () =
  let error : Masc.Keeper_approval_queue_result.storage_error =
    { path = "/tmp/masc-gate-metrics-unavailable"
    ; reason = "current snapshot requires reset"
    }
  in
  let events =
    GM.of_pending_result_for_testing ~base_path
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
  GM.record_tool_skipped_with_append_for_testing ~base_path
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
  let counts = GM.tool_rejection_counts ~base_path ~now_ts:now ~window_minutes:60 () in
  check int "failed append does not create a phantom event" 0 (List.length counts)

let () =
  run "Keeper_gate_tool_events" [
    "tool_rejection_counts", [
      test_case "empty ring" `Quick (with_fresh test_empty_ring);
      test_case "single rejection" `Quick (with_fresh test_single_rejection);
      test_case "window filter" `Quick (with_fresh test_window_filter);
      test_case "deterministic sort" `Quick (with_fresh test_deterministic_sort);
      test_case "ring caps oldest event" `Quick (with_fresh test_ring_caps_oldest_event);
      test_case "rejection counts filter by reads_keeper and include_unattributed" `Quick
        (with_fresh test_rejection_counts_filter_by_keeper_and_unattributed);
    ];
    "projection", [
      test_case "projection shape" `Quick (with_fresh test_projection_shape);
      test_case "pending summary filters by reads_keeper" `Quick
        (with_fresh test_pending_summary_filters_by_reads_keeper);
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
