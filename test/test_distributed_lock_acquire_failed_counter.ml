(* #9645: a refused workspace lock is counted by its key and by why it was
   refused. [Workspace_utils_ops] calls the hook; the metric is installed at
   startup. *)

let () = Masc.Workspace_metric_hooks.install ()

let attempts_spent = Masc_domain.System_error.Attempts_spent { attempts = 50 }

let record_distributed_lock_acquire_failed ~key refusal =
  (Atomic.get Workspace_hooks.distributed_lock_acquire_failed_fn) ~key refusal
;;

let counter_for ~key ~refusal =
  Masc.Otel_metric_store.metric_value_or_zero
    "masc_distributed_lock_acquire_failed_total"
    ~labels:[ ("key", key); ("refusal", refusal) ]
    ()

let test_a_refusal_is_counted_by_key_and_cause () =
  let key = "tasks:.backlog-9645-test" in
  let other_key = "keepers:state-9645-test" in
  let counts () =
    ( counter_for ~key ~refusal:"attempts_spent"
    , counter_for ~key ~refusal:"circular_wait"
    , counter_for ~key:other_key ~refusal:"attempts_spent" )
  in
  let spent, circular, other = counts () in
  record_distributed_lock_acquire_failed ~key attempts_spent;
  record_distributed_lock_acquire_failed ~key Masc_domain.System_error.Circular_wait;
  record_distributed_lock_acquire_failed ~key Masc_domain.System_error.Circular_wait;
  let spent_after, circular_after, other_after = counts () in
  Alcotest.(check (float 0.0001)) "one refusal after its attempts" (spent +. 1.0) spent_after;
  Alcotest.(check (float 0.0001)) "two circular waits" (circular +. 2.0) circular_after;
  Alcotest.(check (float 0.0001)) "none on the other key" other other_after
;;

let () =
  Alcotest.run
    "distributed_lock_acquire_failed_counter_9645"
    [ ( "record"
      , [ Alcotest.test_case "by key and cause" `Quick
            test_a_refusal_is_counted_by_key_and_cause
        ] )
    ]
;;
