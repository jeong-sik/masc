(** Exercise the caller-visible result and the failure counter for each observer. *)

open Masc

let failure_count kind =
  Otel_metric_store.metric_value_or_zero
    Otel_metric_store.metric_telemetry_observe_failures
    ~labels:[ "kind", kind ] ()

let with_failure_metric_hook f =
  let record kind =
    Otel_metric_store.inc_counter Otel_metric_store.metric_telemetry_observe_failures
      ~labels:[ "kind", kind ] ()
  in
  let previous = Atomic.exchange Workspace_hooks.telemetry_observe_failure_fn record in
  Fun.protect
    ~finally:(fun () -> Atomic.set Workspace_hooks.telemetry_observe_failure_fn previous)
    f

let test_observed_outcomes () =
  with_failure_metric_hook (fun () ->
    let kind = "test_observed_outcomes" in
    let before = failure_count kind in
    let observe f = Telemetry_observe.observe_or_fail ~kind f in
    let calls = ref 0 in
    let observed = observe (fun () -> incr calls; 42) in
    Alcotest.(check (result int string)) "success returns the value" (Ok 42) observed;
    Alcotest.(check int) "success runs the callback once" 1 !calls;
    Alcotest.(check (float 0.)) "success preserves the counter" before (failure_count kind);

    let failure = Failure "synthetic observation failure" in
    Alcotest.(check (result int string)) "failure carries the exception text"
      (Error (Printexc.to_string failure)) (observe (fun () -> raise failure));
    Alcotest.(check (float 0.)) "one failed observation" (before +. 1.) (failure_count kind);

    let cancel = Eio.Cancel.Cancelled (Failure "cancel observed operation") in
    Alcotest.check_raises "cancellation escapes" cancel
      (fun () -> ignore (observe (fun () -> raise cancel)));
    Alcotest.(check (float 0.)) "cancellation preserves the counter"
      (before +. 1.) (failure_count kind))

let test_silent_outcomes () =
  with_failure_metric_hook (fun () ->
    let kind = "test_silent_outcomes" in
    let before = failure_count kind in
    let calls = ref 0 in
    Telemetry_observe.observe_silent ~kind (fun () -> incr calls);
    Telemetry_observe.observe_silent ~kind (fun () -> incr calls; failwith "silent failure");
    Alcotest.(check int) "both callbacks ran" 2 !calls;
    let cancel = Eio.Cancel.Cancelled (Failure "cancel silent operation") in
    Alcotest.check_raises "cancellation escapes" cancel
      (fun () -> Telemetry_observe.observe_silent ~kind (fun () -> raise cancel));
    Alcotest.(check (float 0.)) "silent observations preserve the counter"
      before (failure_count kind))

let () =
  Alcotest.run "telemetry_observe"
    [ "outcomes",
      [ Alcotest.test_case "observed" `Quick test_observed_outcomes
      ; Alcotest.test_case "silent" `Quick test_silent_outcomes
      ] ]
