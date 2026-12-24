(** Otel_runtime_observables — computed-sample source regression tests.

    The source must always yield the console-sink and transition-audit
    samples (present from process start: no absence-vs-zero ambiguity),
    omit bus/pool families when those subsystems are not running (unit
    test process), and report watched-store sizes from a real directory
    walk with the per-store cache honored. *)

open Alcotest
module Obs = Masc.Otel_runtime_observables

let sample_names samples = List.map (fun (s : Otel_metrics.sample) -> s.name) samples

let find name samples =
  List.find_opt (fun (s : Otel_metrics.sample) -> String.equal s.name name) samples

let with_temp_masc_root f =
  let root =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "otel-obs-test-%d" (Unix.getpid ()))
  in
  let store = Filename.concat root "tool_calls" in
  Unix.mkdir root 0o755;
  Unix.mkdir store 0o755;
  let oc = open_out (Filename.concat store "2026-06-10.jsonl") in
  output_string oc "{\"a\":1}\n{\"b\":2}\n";
  close_out oc;
  Fun.protect
    ~finally:(fun () ->
      Sys.remove (Filename.concat store "2026-06-10.jsonl");
      Unix.rmdir store;
      Unix.rmdir root)
    (fun () -> f root)

let test_core_samples_always_present () =
  let samples = Obs.For_testing.samples () in
  List.iter
    (fun name ->
      check bool (Printf.sprintf "sample %s present" name) true
        (Option.is_some (find name samples)))
    [ "masc_console_sink_dropped_total"
    ; "masc_console_sink_queue_depth"
    ; "masc_keeper_transition_audit_queue_depth"
    ];
  match find "masc_console_sink_dropped_total" samples with
  | None -> fail "unreachable"
  | Some s -> check bool "dropped is a counter" true (s.kind = Otel_metrics.Counter)

let test_provider_diag_delivery_failures () =
  let module Diag = Llm_provider.Diag in
  let name = Masc.Otel_metric_store.metric_provider_diag_delivery_failures in
  let read () =
    match find name (Obs.For_testing.samples ()) with
    | Some { kind = Otel_metrics.Counter; labels = []; value; _ } -> value
    | None | Some _ -> fail "expected an unlabeled provider diagnostic failure counter"
  in
  let before = read () in
  let emit exn =
    Diag.with_sink (fun _ ~ctx:_ _ -> raise exn)
      (fun () -> Diag.warn "test" "observer failed")
  in
  emit (Failure "sink unavailable");
  let exception Cancel in
  (match emit (Fun.Finally_raised (Eio.Cancel.Cancelled Cancel)) with
   | exception Fun.Finally_raised (Eio.Cancel.Cancelled Cancel) -> ()
   | () -> fail "the sink swallowed cancellation");
  check (float 0.) "ordinary failure counted once" (before +. 1.) (read ());
  with_temp_masc_root (fun root ->
    let module Store = Masc.Otel_metric_store in
    ignore (Obs.For_testing.write_samples_to_store ~masc_root:root () : int);
    match Store.snapshot_named name, find name (Store.otel_samples_for_test ()) with
    | [ { metric_type = Store.Counter; value; _ } ], Some { kind = Otel_metrics.Counter; _ } ->
      check (float 0.) "stored total matches the observed count" (read ()) value
    | _ -> fail "expected a single cumulative counter in storage and export")

let test_store_observations_match_the_publication () =
  with_temp_masc_root @@ fun root ->
  let stamp = Masc.Otel_metric_store.metric_runtime_observables_last_write_unixtime in
  let refresh generation =
    (* Alternating roots forces fresh walks independently of the TTL policy. *)
    let masc_root = if generation mod 2 = 0 then root else Filename.concat root "other" in
    let wall_time () = float_of_int generation in
    if Obs.For_testing.write_samples_to_store ~wall_time ~masc_root () = 0 then
      failwith "runtime sample rejected" in
  let matches () =
    match Obs.read ~names:[stamp] with
    | [metric], (_ :: _ as stores) ->
      List.for_all (fun (store : Obs.store_observation) ->
        Float.equal metric.value store.observed_at) stores
    | _ -> false in
  Obs.For_testing.reset_store_cache ();
  refresh 0;
  let writer = Domain.spawn (fun () -> for n = 1 to 100 do refresh n done) in
  let coherent = ref true in
  for _ = 1 to 1000 do if not (matches ()) then coherent := false done;
  Domain.join writer;
  check bool "the observed rows and refresh stamp belong to one publication" true
    (!coherent && matches ())

let test_bus_and_pool_absent_without_subsystems () =
  let names = sample_names (Obs.For_testing.samples ()) in
  List.iter
    (fun prefix ->
      check bool
        (Printf.sprintf "no %s* without the subsystem" prefix)
        false
        (List.exists (fun n -> String.starts_with ~prefix n) names))
    [ "masc_event_bus_"; "masc_pool_" ]

let test_departed_subscriber_withdrawn () =
  let module Store = Masc.Otel_metric_store in
  let module Bus = Agent_core.Event_bus in
  Eio_main.run @@ fun _ ->
  with_temp_masc_root @@ fun masc_root ->
  let masc_bus = Bus.create () in
  let config = Result.get_ok (Bus.subscription_config ~capacity:1 ~overflow:Bus.Drop_oldest) in
  let sub = Bus.subscribe ~config ~purpose:"viewer" masc_bus in
  let refresh () =
    ignore (Obs.For_testing.write_samples_to_store ~masc_bus ~masc_root () : int)
  in
  let names =
    [ Store.metric_bus_subscriber_depth; Store.metric_bus_subscriber_dropped
    ; Store.metric_agent_core_bus_capacity ]
  in
  let rows () = Store.snapshot_names names in
  Bus.publish masc_bus (Bus.mk_event (Bus.Custom ("test.tick", `Int 1)));
  Bus.publish masc_bus (Bus.mk_event (Bus.Custom ("test.tick", `Int 2)));
  refresh ();
  check int "depth, drops and capacity" 3 (List.length (rows ()));
  List.iter (fun (row : Store.metric) ->
    check bool "live aggregates are gauges" true (row.metric_type = Gauge);
    check (float 0.) "one active subscriber with a full queue and one drop" 1. row.value)
    (rows ());
  Bus.unsubscribe masc_bus sub;
  refresh ();
  check int "no stale subscriber rows" 0 (List.length (rows ()));
  check bool "OTLP has no stale series" false
    (List.exists (fun (s : Otel_metrics.sample) -> List.mem s.name names)
       (Store.otel_samples_for_test ()));
  check (option (float 0.)) "the bus remains present with zero subscribers"
    (Some 0.) (Store.get_metric_value Store.metric_bus_subscribers ~labels:["bus","masc_domain"] ())

let store_metric name store samples =
  List.find_opt
    (fun (sample : Otel_metrics.sample) ->
       String.equal sample.name name && sample.labels = [ "store", store ])
    samples
;;

let test_store_refresh_withdraws_the_old_total () =
  with_temp_masc_root (fun root ->
    Obs.For_testing.reset_store_cache ();
    let dir = Filename.concat root "tool_calls" in
    let moved = Filename.concat root "moved-store" in
    let sample elapsed wall_time =
      ignore
        (Obs.For_testing.write_samples_to_store
           ~elapsed:(fun () -> elapsed) ~wall_time:(fun () -> wall_time)
           ~masc_root:root ()
         : int);
      Obs.For_testing.store_metrics ()
    in
    let bytes samples =
      store_metric "masc_store_bytes" "tool_calls" samples
      |> Option.map (fun s -> s.Otel_metrics.value)
    in
    let observed_at samples =
      store_metric "masc_store_observed_at_unixtime" "tool_calls" samples
      |> Option.map (fun s -> s.Otel_metrics.value)
    in
    let current = sample 100.0 200.0 in
    check (option (float 0.0)) "both lines in the regular file contribute" (Some 16.0) (bytes current);
    Unix.rename dir moved;
    Fun.protect ~finally:(fun () -> Unix.rename moved dir) (fun () ->
      let cached = sample 130.0 180.0 in
      check (option (float 0.0)) "the cache preserves the observed time" (Some 200.0)
        (observed_at cached);
      check (option (float 0.0)) "cached total" (Some 16.0) (bytes cached);
      let removed = sample 200.0 190.0 in
      check (option (float 0.0)) "the removed store has no current total" None (bytes removed);
      check (option (float 0.0)) "the missing path was observed after a wall-clock rollback" (Some 190.0)
        (observed_at removed);
      check bool "the collector receives a missing observation" true
        (List.exists
           (fun (s : Otel_metrics.sample) ->
              s.name = "masc_store_observation_status"
              && s.labels = [ "status", "missing"; "store", "tool_calls" ]
              && Float.equal s.value 1.0)
           removed)))
;;

(* The walk runs on the domain pool when one is installed. Inline (no
   pool, no Eio) and pooled (one-domain pool inside Eio) must report the
   same store sizes. *)
let store_sizes samples =
  List.filter_map
    (fun (s : Otel_metrics.sample) ->
      if String.equal s.name "masc_store_bytes" || String.equal s.name "masc_store_files"
      then Some (s.name, s.labels, s.value)
      else None)
    samples
;;

let test_store_walk_matches_on_the_pool () =
  with_temp_masc_root (fun root ->
    Obs.For_testing.reset_store_cache ();
    ignore (Obs.For_testing.write_samples_to_store ~masc_root:root () : int);
    let inline = store_sizes (Obs.For_testing.store_metrics ()) in
    check bool "inline walk reports the store" true (inline <> []);
    let pooled =
      Eio_main.run (fun env ->
        Eio.Switch.run (fun sw ->
          let pool =
            Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env)
          in
          Domain_pool_ref.set pool;
          Fun.protect
            ~finally:Domain_pool_ref.clear_for_tests
            (fun () ->
              Obs.For_testing.reset_store_cache ();
              ignore (Obs.For_testing.write_samples_to_store ~masc_root:root () : int);
              store_sizes (Obs.For_testing.store_metrics ()))))
    in
    check
      (list (triple string (list (pair string string)) (float 0.0)))
      "pooled walk reports the same sizes"
      inline
      pooled)
;;

(* The Discord and Slack gateways start after this call returns, so the call
   must not last as long as the walk over the stores. *)
let test_the_first_walk_does_not_hold_the_caller () =
  with_temp_masc_root (fun masc_root ->
    Obs.For_testing.reset_store_cache ();
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      Eio.Switch.run (fun sw ->
        Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
        Fun.protect
          ~finally:Domain_pool_ref.clear_for_tests
          (fun () ->
            let walked () = List.length (snd (Obs.read ~names:[])) in
            Obs.start_store_writer ~sw ~clock ~masc_root ();
            check int "no walk is over when the call returns" 0 (walked ());
            let rec await_first_walk () =
              if walked () = 0
              then (
                Eio.Time.sleep clock 0.01;
                await_first_walk ())
            in
            Eio.Time.with_timeout_exn clock 20.0 await_first_walk))))
;;

let test_fd_samples_present () =
  let samples = Obs.For_testing.samples () in
  check bool "active-operation gauge present" true
    (Option.is_some (find "masc_fd_active_operations" samples));
  check bool "typed resource-error counter present" true
    (Option.is_some (find "masc_fd_resource_errors_total" samples));
  check bool "legacy pressure gauge absent" true
    (Option.is_none (find "masc_fd_pressure_active" samples))

(* The ordinary runtime gauges are still readable with no collector. *)
let test_store_writer_lands_samples_in_cells () =
  with_temp_masc_root (fun root ->
    Obs.For_testing.reset_store_cache ();
    let written = Obs.For_testing.write_samples_to_store ~masc_root:root () in
    check bool "writer reports the sample count" true (written > 0);
    let samples = Obs.For_testing.samples () in
    let queue =
      List.find
        (fun (s : Otel_metrics.sample) ->
          String.equal s.name "masc_console_sink_queue_depth")
        samples
    in
    check (float 0.0)
      "console queue depth readable from the store with no collector"
      queue.value
      (Masc.Otel_metric_store.metric_value_or_zero
         "masc_console_sink_queue_depth"
         ()))

let () =
  run "otel_runtime_observables"
    [ ( "samples"
      , [ test_case "core samples always present" `Quick test_core_samples_always_present
        ; test_case "diagnostic sink failure is visible and cancellation propagates" `Quick
            test_provider_diag_delivery_failures
        ; test_case "bus/pool absent without subsystems" `Quick
            test_bus_and_pool_absent_without_subsystems
        ; test_case "refresh withdraws a removed store's total" `Quick
            test_store_refresh_withdraws_the_old_total
        ; test_case "remove departed subscriptions at the next observation" `Quick
            test_departed_subscriber_withdrawn
        ; test_case "read published stores and their stamp together" `Quick
            test_store_observations_match_the_publication
        ; test_case "fd samples present" `Quick test_fd_samples_present
        ; test_case "store walk matches on the pool" `Quick test_store_walk_matches_on_the_pool
        ; test_case "the first walk does not hold the caller" `Quick
            test_the_first_walk_does_not_hold_the_caller
        ; test_case "store writer lands samples in cells (masc#29023)" `Quick
            test_store_writer_lands_samples_in_cells
        ] )
    ]
