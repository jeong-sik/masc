(** Tests for Tool_metrics — per-tool timing and success/failure metrics *)

module M = Tool_metrics
module R = Tool_result

let setup () = M.clear ()

let make_result ~name ~success ~duration_ms : R.result =
  if success
  then R.Completed { retained_artifacts = []; content_blocks = None; R.tool_name = name; data = `Null; metadata = None; duration_ms }
  else
    R.Failed
      { R.class_ = Runtime_failure
      ; effect_disposition = R.Effect_outcome_unknown
      ; message = ""
      ; data_source = R.Explicit_data `Null
      ; metadata = None
      ; tool_name = name
      ; duration_ms
      }

let measured (s : M.tool_stats) =
  match s.latency with None -> Alcotest.fail "missing latency" | Some t -> t

let test_record_and_stats () =
  setup ();
  M.record (make_result ~name:"t1" ~success:true ~duration_ms:10.0);
  M.record (make_result ~name:"t1" ~success:true ~duration_ms:20.0);
  M.record (make_result ~name:"t1" ~success:false ~duration_ms:5.0);
  M.record
    (R.Deferred
       { R.retained_artifacts = []; tool_name = "t1"; data = `Null; metadata = None; content_blocks = None; duration_ms = 7.0 });
  match M.stats_for "t1" with
  | Some s ->
    Alcotest.(check int) "call_count" 4 s.call_count;
    Alcotest.(check int) "success" 2 s.success_count;
    Alcotest.(check int) "deferred" 1 s.deferred_count;
    Alcotest.(check int) "failure" 1 s.failure_count;
    Alcotest.(check bool) "mean > 0" true ((measured s).mean_ms > 0.0)
  | None -> Alcotest.fail "expected stats"

let test_percentiles () =
  setup ();
  (* Insert 100 values: 1.0, 2.0, ..., 100.0 *)
  for i = 1 to 100 do
    M.record (make_result ~name:"perc" ~success:true
                ~duration_ms:(float_of_int i))
  done;
  match M.stats_for "perc" with
  | Some s ->
    let s = measured s in
    Alcotest.(check bool) "p50 ~ 50" true (s.p50_ms >= 49.0 && s.p50_ms <= 51.0);
    Alcotest.(check bool) "p95 ~ 95" true (s.p95_ms >= 94.0 && s.p95_ms <= 96.0);
    Alcotest.(check bool) "p99 ~ 99" true (s.p99_ms >= 98.0 && s.p99_ms <= 100.0);
    Alcotest.(check bool) "mean ~ 50.5" true (s.mean_ms >= 49.0 && s.mean_ms <= 52.0)
  | None -> Alcotest.fail "expected stats"

let reference_percentile values p =
  let sorted = Array.of_list values in
  Array.sort Float.compare sorted;
  let index =
    Float.to_int
      (Float.round (Float.of_int (Array.length sorted - 1) *. p))
  in
  sorted.(index)

let test_metric_rank_boundaries () =
  let open Tool_measurement in
  let check label p count expected =
    Alcotest.(check (option int)) label expected (rank p ~count)
  in
  List.iter (fun p ->
    check "no samples" p 0 None;
    check "single sample" p 1 (Some 0)) [ P50; P95; P99 ];
  check "median tie goes up" P50 2 (Some 1);
  check "p95 tie goes up" P95 11 (Some 10);
  check "p99 tie goes up" P99 51 (Some 50);
  let last = max_int - 1 in
  check "median at the int boundary" P50 max_int (Some (last / 2));
  check "p95 at the int boundary" P95 max_int
    (Some (last - (last / 20) - if last mod 20 > 10 then 1 else 0));
  check "p99 at the int boundary" P99 max_int
    (Some (last - (last / 100) - if last mod 100 > 50 then 1 else 0))

let test_incremental_percentiles_match_sorted_reference () =
  setup ();
  let random = Random.State.make [| 0x32009; 0x5eed |] in
  let values =
    List.init 20_000 (fun _ -> Float.of_int (Random.State.int random 1_000))
  in
  List.iter
    (fun duration_ms ->
       M.record
         (make_result ~name:"reference" ~success:true ~duration_ms))
    values;
  match M.stats_for "reference" with
  | None -> Alcotest.fail "expected reference stats"
  | Some stats ->
    Alcotest.(check int) "all samples retained" 20_000 stats.call_count;
    let stats = measured stats in
    Alcotest.(check (float 1e-12))
      "p50 matches sorted reference"
      (reference_percentile values 0.50)
      stats.p50_ms;
    Alcotest.(check (float 1e-12))
      "p95 matches sorted reference"
      (reference_percentile values 0.95)
      stats.p95_ms;
    Alcotest.(check (float 1e-12))
      "p99 matches sorted reference"
      (reference_percentile values 0.99)
      stats.p99_ms

let test_monotonic_unique_durations_remain_exact () =
  setup ();
  for value = 1 to 50_000 do
    M.record
      (make_result
         ~name:"monotonic"
         ~success:true
         ~duration_ms:(Float.of_int value))
  done;
  for value = 50_000 downto 1 do
    M.record
      (make_result
         ~name:"monotonic"
         ~success:true
         ~duration_ms:(Float.of_int value))
  done;
  match M.stats_for "monotonic" with
  | None -> Alcotest.fail "expected monotonic stats"
  | Some stats ->
    Alcotest.(check int) "all monotonic samples retained" 100_000 stats.call_count;
    let stats = measured stats in
    Alcotest.(check (float 1e-12)) "monotonic p50" 25_001.0 stats.p50_ms;
    Alcotest.(check (float 1e-12)) "monotonic p95" 47_500.0 stats.p95_ms;
    Alcotest.(check (float 1e-12)) "monotonic p99" 49_500.0 stats.p99_ms

let test_unknown_tool () =
  setup ();
  Alcotest.(check bool) "none" true (Option.is_none (M.stats_for "ghost"))

let test_all_stats_sorted () =
  setup ();
  M.record (make_result ~name:"rarely" ~success:true ~duration_ms:1.0);
  for _ = 1 to 5 do
    M.record (make_result ~name:"often" ~success:true ~duration_ms:2.0)
  done;
  let all = M.all_stats () in
  Alcotest.(check int) "2 tools" 2 (List.length all);
  Alcotest.(check string) "most called first" "often" (List.hd all).tool_name

let test_to_json () =
  setup ();
  M.record (make_result ~name:"j1" ~success:true ~duration_ms:10.0);
  match M.stats_for "j1" with
  | Some s ->
    let json = M.to_json s in
    (match json with
     | `Assoc fields ->
       Alcotest.(check bool) "has tool_name" true
         (List.exists (fun (k, _) -> k = "tool_name") fields);
       Alcotest.(check bool) "has p50" true
         (List.exists (fun (k, _) -> k = "p50_ms") fields)
     | _ -> Alcotest.fail "expected Assoc")
  | None -> Alcotest.fail "expected stats"

let test_all_to_json () =
  setup ();
  M.record (make_result ~name:"a" ~success:true ~duration_ms:1.0);
  M.record (make_result ~name:"b" ~success:false ~duration_ms:2.0);
  match M.all_to_json () with
  | `List l -> Alcotest.(check int) "2 entries" 2 (List.length l)
  | _ -> Alcotest.fail "expected List"

let test_replace_samples_is_atomic_and_idempotent () =
  setup ();
  M.record (make_result ~name:"stale" ~success:true ~duration_ms:99.0);
  let replace () =
    M.replace_samples (fun add ->
      add
        { M.tool_name = "alpha"
        ; disposition = M.Completed
        ; duration_ms = 10.0
        };
      add
        { M.tool_name = "alpha"
        ; disposition = M.Deferred
        ; duration_ms = 20.0
        };
      add
        { M.tool_name = "beta"
        ; disposition = M.Failed
        ; duration_ms = 30.0
        };
      Ok "loaded")
  in
  Alcotest.(check (result string string))
    "producer result"
    (Ok "loaded")
    (replace ());
  Alcotest.(check bool) "old snapshot replaced" true
    (Option.is_none (M.stats_for "stale"));
  let alpha = Option.get (M.stats_for "alpha") in
  Alcotest.(check int) "alpha calls" 2 alpha.call_count;
  Alcotest.(check int) "alpha completed" 1 alpha.success_count;
  Alcotest.(check int) "alpha deferred" 1 alpha.deferred_count;
  Alcotest.(check (result string string))
    "same producer can replace again"
    (Ok "loaded")
    (replace ());
  Alcotest.(check int)
    "second replacement does not double count"
    2
    (Option.get (M.stats_for "alpha")).call_count

let test_replace_samples_keeps_snapshot_on_error () =
  setup ();
  M.record (make_result ~name:"live" ~success:true ~duration_ms:4.0);
  let result =
    M.replace_samples (fun add ->
      add
        { M.tool_name = "partial"
        ; disposition = M.Completed
        ; duration_ms = 1.0
        };
      Error "read failed")
  in
  Alcotest.(check (result string string)) "producer error" (Error "read failed") result;
  Alcotest.(check bool) "partial snapshot not published" true
    (Option.is_none (M.stats_for "partial"));
  Alcotest.(check int)
    "existing snapshot retained"
    1
    (Option.get (M.stats_for "live")).call_count

let test_all_stats_reuses_and_invalidates_snapshot () =
  setup ();
  M.record (make_result ~name:"cached" ~success:true ~duration_ms:1.0);
  let first = M.all_stats () in
  let second = M.all_stats () in
  Alcotest.(check bool) "sequential read reuses snapshot" true (first == second);
  let concurrent =
    List.init 8 (fun _ -> Domain.spawn M.all_stats) |> List.map Domain.join
  in
  Alcotest.(check bool)
    "concurrent reads reuse snapshot"
    true
    (List.for_all (fun snapshot -> snapshot == first) concurrent);
  M.record (make_result ~name:"cached" ~success:true ~duration_ms:2.0);
  let after_record = M.all_stats () in
  Alcotest.(check bool)
    "record invalidates snapshot"
    true
    (after_record != first);
  Alcotest.(check int)
    "recomputed count"
    2
    (List.hd after_record).call_count;
  let replace_result =
    M.replace_samples (fun add ->
      add
        { M.tool_name = "replacement"
        ; disposition = M.Failed
        ; duration_ms = 3.0
        };
      Ok ())
  in
  Alcotest.(check (result unit string)) "replacement succeeds" (Ok ()) replace_result;
  let after_replace = M.all_stats () in
  Alcotest.(check bool)
    "replacement invalidates snapshot"
    true
    (after_replace != after_record);
  Alcotest.(check string)
    "replacement published"
    "replacement"
    (List.hd after_replace).tool_name

let test_committed_snapshot_observer () =
  setup ();
  let seen = ref [] in
  let unsubscribe = M.subscribe_written (fun () ->
    let count = List.fold_left (fun n (stats : M.tool_stats) -> n + stats.call_count)
        0 (M.all_stats ()) in
    seen := count :: !seen)
  in
  Fun.protect ~finally:unsubscribe (fun () ->
    let stop_failing = M.subscribe_written (fun () -> raise Exit) in
    Fun.protect ~finally:stop_failing (fun () ->
      M.record (make_result ~name:"observed" ~success:true ~duration_ms:1.0);
      let rejected = M.replace_samples (fun _ -> Error "not committed") in
      Alcotest.(check (result unit string)) "failed producer" (Error "not committed") rejected;
      let replaced = M.replace_samples (fun add ->
        List.iter add
          [{ M.tool_name = "replacement"; disposition = Completed; duration_ms = 2.0 };
           { M.tool_name = "replacement"; disposition = Failed; duration_ms = 3.0 }];
        Ok ()) in
      Alcotest.(check (result unit string)) "replacement" (Ok ()) replaced;
      ignore (M.all_stats ());
      ignore (M.stats_for "replacement");
      M.clear ();
      Alcotest.(check (list int)) "only published snapshots notify" [0; 2; 1] !seen);
    unsubscribe ();
    unsubscribe ();
    M.record (make_result ~name:"retired" ~success:true ~duration_ms:1.0);
    Alcotest.(check (list int)) "withdrawal is idempotent" [0; 2; 1] !seen)

let test_unavailable_duration_keeps_outcome () =
  let bad = [ Float.nan; Float.infinity; Float.neg_infinity; -5.0 ] in
  let run add =
    List.iter (fun ms -> add "missing" M.Failed ms) bad;
    add "mixed" M.Deferred Float.nan;
    add "mixed" M.Completed Float.infinity;
    add "mixed" M.Failed (-5.);
    add "mixed" M.Completed 40.;
    add "zero" M.Completed 0.
  in
  let verify () =
    let stats name = match M.stats_for name with Some s -> s | None -> Alcotest.fail name in
    let missing = stats "missing" in
    Alcotest.(check int) "failure count" 4 missing.failure_count;
    Alcotest.(check bool) "no duration observations" true (Option.is_none missing.latency);
    let open Yojson.Safe.Util in
    let json = M.to_json missing in
    Alcotest.(check int) "no measurements" 0 (json |> member "duration_observed_count" |> to_int);
    List.iter (fun name ->
      Alcotest.(check bool) name true (List.assoc name (to_assoc json) = `Null))
      [ "p50_ms"; "p95_ms"; "p99_ms"; "mean_ms" ];
    let s = stats "mixed" in
    Alcotest.(check (list int)) "dispositions preserved" [ 4; 2; 1; 1 ]
      [ s.call_count; s.success_count; s.deferred_count; s.failure_count ];
    let sample = measured s in
    Alcotest.(check int) "one measured" 1 sample.observed_count;
    Alcotest.(check (list (float 0.))) "valid population" [ 40.; 40.; 40.; 40. ]
      [ sample.mean_ms; sample.p50_ms; sample.p95_ms; sample.p99_ms ];
    let zero = measured (stats "zero") in
    Alcotest.(check int) "actual zero is measured" 1 zero.observed_count;
    Alcotest.(check (float 0.)) "actual zero is retained" 0. zero.p95_ms
  in
  setup ();
  run (fun name disposition duration_ms ->
    let result = match disposition with
      | M.Completed -> make_result ~name ~success:true ~duration_ms
      | M.Failed -> make_result ~name ~success:false ~duration_ms
      | M.Deferred ->
          R.Deferred { retained_artifacts = []; data = `Null; content_blocks = None;
                       metadata = None; tool_name = name; duration_ms }
    in
    M.record result);
  verify ();
  let result = M.replace_samples (fun add ->
    run (fun tool_name disposition duration_ms -> add { M.tool_name; disposition; duration_ms });
    Ok ())
  in
  Alcotest.(check (result unit string)) "replace" (Ok ()) result;
  verify ()

let test_large_finite_mean () =
  setup ();
  for _ = 1 to 2 do
    M.record (make_result ~name:"large" ~success:true ~duration_ms:Float.max_float)
  done;
  let s = match M.stats_for "large" with Some s -> measured s | None -> Alcotest.fail "missing tool" in
  Alcotest.(check (float 0.)) "finite mean" Float.max_float s.mean_ms;
  ignore (M.all_to_json () |> Yojson.Safe.to_string)

let () =
  Alcotest.run "Tool_metrics" [
    "recording", [
      Alcotest.test_case "record and stats" `Quick test_record_and_stats;
      Alcotest.test_case "unknown tool" `Quick test_unknown_tool;
      Alcotest.test_case "committed snapshot observer" `Quick test_committed_snapshot_observer;
      Alcotest.test_case "only measured calls contribute to latency" `Quick test_unavailable_duration_keeps_outcome;
      Alcotest.test_case "finite mean without overflowing a sum" `Quick test_large_finite_mean;
    ];
    "percentiles", [
      Alcotest.test_case "empty, tie and full-width ranks" `Quick test_metric_rank_boundaries;
      Alcotest.test_case "p50/p95/p99" `Quick test_percentiles;
      Alcotest.test_case
        "incremental values match sorted reference"
        `Quick
        test_incremental_percentiles_match_sorted_reference;
      Alcotest.test_case
        "monotonic unique values remain exact"
        `Quick
        test_monotonic_unique_durations_remain_exact;
    ];
    "aggregation", [
      Alcotest.test_case "sorted by count" `Quick test_all_stats_sorted;
      Alcotest.test_case "to_json" `Quick test_to_json;
      Alcotest.test_case "all_to_json" `Quick test_all_to_json;
    ];
    "replacement", [
      Alcotest.test_case
        "sample replacement is atomic and idempotent"
        `Quick
        test_replace_samples_is_atomic_and_idempotent;
      Alcotest.test_case
        "failed replacement keeps current snapshot"
        `Quick
        test_replace_samples_keeps_snapshot_on_error;
    ];
    "snapshot cache", [
      Alcotest.test_case
        "reuses reads and invalidates on writes"
        `Quick
        test_all_stats_reuses_and_invalidates_snapshot;
    ];
  ]
