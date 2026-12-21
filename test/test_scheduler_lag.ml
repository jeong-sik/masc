open Alcotest

let record_all t lags =
  List.iter (fun lag_s -> Scheduler_lag.For_testing.record t ~lag_s) lags
;;

let has_field fields key value = List.mem (key, value) fields

let test_percentiles_over_recorded_samples () =
  let t = Scheduler_lag.create ~interval_s:0.1 ~window:16 () in
  record_all t [ 0.001; 0.002; 0.003; 0.004; 0.005; 0.006; 0.007; 0.008; 0.009; 1.5 ];
  match Scheduler_lag.summarize t with
  | None -> fail "ten samples were recorded"
  | Some s ->
    check int "samples" 10 s.samples;
    (* nearest rank: ceil(0.5 * 10) = 5 -> the fifth smallest, 5ms *)
    check (float 1e-6) "p50" 5.0 s.p50_ms;
    (* ceil(0.95 * 10) = 10 and ceil(0.99 * 10) = 10 -> the largest *)
    check (float 1e-6) "p95" 1500.0 s.p95_ms;
    check (float 1e-6) "p99" 1500.0 s.p99_ms;
    check (float 1e-6) "max" 1500.0 s.max_ms;
    check int "stalls" 1 s.stalls
;;

let test_ring_keeps_only_the_window () =
  let t = Scheduler_lag.create ~interval_s:0.1 ~window:4 () in
  record_all t [ 9.0; 9.0; 0.1; 0.2; 0.3; 0.4 ];
  match Scheduler_lag.summarize t with
  | None -> fail "samples were recorded"
  | Some s ->
    check int "window" 4 s.samples;
    check (float 1e-6) "max after the two 9s were overwritten" 400.0 s.max_ms;
    check int "stalls" 0 s.stalls
;;

(* What the summary must report, computed the plain way: sort a copy and read
   the nearest ranks off it. *)
let sorted_reference lags =
  let xs = Array.of_list lags in
  Array.sort Float.compare xs;
  let n = Array.length xs in
  let at p = xs.(((p * n) + 99) / 100 - 1) in
  at 50, at 95, at 99, xs.(n - 1)
;;

(* Sample sets shaped like a ring can hold: sizes around the ranks' rounding
   edges and the default window, heavy duplicates, runs already in order or
   reversed, and a tail of stalls. *)
let reference_cases () =
  let state = Random.State.make [| 20260929 |] in
  let random_lags n ~distinct =
    List.init n (fun _ ->
      if Random.State.int state 100 < 3
      then 1.0 +. Random.State.float state 4.0
      else Float.of_int (Random.State.int state distinct) *. 0.0005)
  in
  let sizes = [ 1; 2; 3; 4; 5; 19; 20; 21; 99; 100; 101; 599; 600 ] in
  let shaped n =
    let lags = random_lags n ~distinct:1000 in
    [ lags
    ; random_lags n ~distinct:3
    ; List.init n (fun _ -> 0.002)
    ; List.sort Float.compare lags
    ; List.rev (List.sort Float.compare lags)
    ]
  in
  (* Invalid inputs must not shift ranks or count as samples. *)
  let with_nan n =
    random_lags n ~distinct:1000
    |> List.mapi (fun i x -> if i mod 7 = 0 then Float.nan else x)
  in
  List.concat_map shaped sizes
  @ [ with_nan 50; with_nan 600 ]
  @ List.init 200 (fun _ ->
    random_lags (1 + Random.State.int state 600) ~distinct:(1 + Random.State.int state 50))
;;

(* Lags that climb smoothly from a fifth of a millisecond, to 20 ms at the
   top. *)
let climb ~steps step = 0.0002 +. (0.02 *. Float.of_int step /. Float.of_int steps)

(* A lag that rises and falls within the window, and one that climbs twice. *)
let rise_and_fall n = Array.init n (fun i -> climb ~steps:(n / 2) (Int.min i (n - 1 - i)))
let two_climbs n = Array.init n (fun i -> climb ~steps:(n / 2) (i mod (n / 2)))

(* The samples of [shape] as a ring holds them when recording started
   [offset] samples into it. *)
let from_offset shape offset =
  let n = Array.length shape in
  List.init n (fun i -> shape.((i + offset) mod n))
;;

(* Compare every rotation in the default window, plus a much larger
   rise and fall that crosses the physical ring boundary. *)
let smooth_cases () =
  let n = Scheduler_lag.default_window in
  let large_window = 60_000 in
  from_offset (rise_and_fall large_window) ((large_window / 2) + 1) ::
  List.concat_map
    (fun shape -> List.init n (from_offset shape))
    [ rise_and_fall n; two_climbs n ]
;;

let test_percentiles_match_a_full_sort () =
  List.iteri
    (fun case lags ->
       let n = List.length lags in
       let t = Scheduler_lag.create ~interval_s:0.1 ~window:n () in
       record_all t lags;
       let lags = List.filter (fun x -> Float.is_finite x && x >= 0.) lags in
       let n = List.length lags in
       let p50, p95, p99, largest = sorted_reference lags in
       let ms seconds = seconds *. 1000.0 in
       match Scheduler_lag.summarize t with
       | None -> fail (Printf.sprintf "case %d: %d samples were recorded" case n)
       | Some s ->
         let exact label expected actual =
           check (float 0.0) (Printf.sprintf "case %d (n=%d) %s" case n label) expected actual
         in
         check int "valid samples" n s.samples;
         exact "p50" (ms p50) s.p50_ms;
         exact "p95" (ms p95) s.p95_ms;
         exact "p99" (ms p99) s.p99_ms;
         exact "max" (ms largest) s.max_ms;
         (* The ring holds the samples in the order they were recorded here,
            and the mean adds them in that order. *)
         exact "mean" (ms (List.fold_left ( +. ) 0.0 lags /. Float.of_int n)) s.mean_ms)
    (reference_cases () @ smooth_cases ())
;;

let test_valid_measurements_keep_their_place () =
  let t = Scheduler_lag.create ~window:4 () in
  let invalid = [ Float.nan; Float.infinity; Float.neg_infinity ] in
  let inject () =
    record_all t (-1. :: Float.max_float :: invalid);
    List.iter (Scheduler_lag.For_testing.record_lag_ms t) invalid
  in
  inject ();
  check bool "unavailable lags leave the ring empty" true
    (Option.is_none (Scheduler_lag.summarize t));
  record_all t [ 0.; 0.050; 0.200; 1.0 ];
  inject ();
  let lag = Scheduler_lag.compute_lag_percentiles t in
  check int "invalid measurements do not evict samples" 4 lag.samples;
  check (float 0.) "zero participates in ranks" 50. lag.p50_ms;
  check int "strictly above 50 ms" 2 lag.over_50ms_count;
  check int "strictly above 200 ms" 1 lag.over_200ms_count;
  check int "one second counts as a stall" 1 lag.stalls;
  record_all t [ 0.004; 0.003; 0.002; 0.001; 0.000; 1.5; 1.2; 2.; 0.01 ];
  inject ();
  let lag = Scheduler_lag.compute_lag_percentiles t in
  check (float 0.) "median after multiple wraps" 1200. lag.p50_ms;
  check int "stalls after multiple wraps" 3 lag.stalls
;;

(* [/health] reports the two domains side by side, so a sample of one must
   not show in the other. Neither probe runs in this process. *)
let test_serving_ring_is_apart_from_the_main_one () =
  Scheduler_lag.For_testing.record Scheduler_lag.serving ~lag_s:0.25;
  check
    bool
    "the main ring holds no sample"
    true
    (Option.is_none (Scheduler_lag.summarize Scheduler_lag.global));
  match Scheduler_lag.summarize Scheduler_lag.serving with
  | Some { samples; max_ms; _ } ->
    check int "the serving ring holds the one sample" 1 samples;
    check (float 0.001) "at its value" 250.0 max_ms
  | None -> fail "the serving ring holds no sample"
;;

let test_empty_ring_has_no_percentiles () =
  let t = Scheduler_lag.create () in
  let fields = Scheduler_lag.to_fields t in
  check bool "not started" true (has_field fields "probe" (`String "not_started"));
  check bool "no top-level p50" false (List.mem_assoc "p50_ms" fields);
  check bool "no top-level samples" false (List.mem_assoc "samples" fields);
  match List.assoc_opt "lag" fields with
  | Some (`Assoc lag_fields) ->
    check bool "lag.samples 0" true (has_field lag_fields "samples" (`Int 0));
    check bool "no lag.p50 when empty" false (List.mem_assoc "p50_ms" lag_fields)
  | _ -> fail "expected lag object in to_fields"
;;

let test_invalid_shape_is_refused () =
  List.iter
    (fun interval_s ->
      check_raises
        "interval and reported shape must be finite and positive"
        (Invalid_argument "Scheduler_lag.create: interval_s must give a positive monotonic span")
        (fun () -> ignore (Scheduler_lag.create ~interval_s ())))
    [ 0.; 0.5e-9; -0.1; Float.nan; Float.infinity; Float.neg_infinity; Float.max_float ];
  check_raises
    "zero window"
    (Invalid_argument "Scheduler_lag.create: window must be positive")
    (fun () -> ignore (Scheduler_lag.create ~window:0 ()))
;;

(* Reading the clock itself costs a millisecond. Only the time after
   the deadline passed to [sleep_until] belongs to the measurement. *)
let test_probe_measures_from_the_scheduled_deadline () =
  Eio_main.run @@ fun _ ->
  let module Clock = struct
    type t = unit
    type time = Mtime.t
    let next = ref Mtime.min_stamp
    let overshoots = ref [ 0L; 50_000_000L; 200_000_000L; 1_000_000_000L ]
    let advance at ns =
      next := Option.get (Mtime.add_span at (Mtime.Span.of_uint64_ns ns))
    let now () =
      let at = !next in
      advance at 1_000_000L;
      at
    let sleep_until () deadline =
      match !overshoots with
      | [] -> raise Exit
      | ns :: rest ->
        advance deadline ns;
        overshoots := rest
  end in
  let mono_clock = Eio.Resource.T ((), Eio.Time.Pi.clock (module Clock)) in
  let t = Scheduler_lag.create ~interval_s:0.1 () in
  Eio.Switch.run (fun sw -> Scheduler_lag.start ~sw ~mono_clock t);
  let lag = Scheduler_lag.compute_lag_percentiles t in
  check int "one sample per completed sleep" 4 lag.samples;
  check (float 0.) "median excludes pre-sleep work" 50. lag.p50_ms;
  check int "over 50 ms" 2 lag.over_50ms_count;
  check int "over 200 ms" 1 lag.over_200ms_count;
  check int "stalls" 1 lag.stalls;
  check bool "clock termination is visible" true
    (has_field (Scheduler_lag.to_fields t) "probe" (`String "stopped"))
;;

(* The probe records on a real scheduler, says [running] while it does, and
   says [cancelled] once the switch that owned it is gone. The wait is a
   deadline, not a fixed sleep: a loaded test runner may stall the domain
   for longer than a few probe periods. *)
let live_probe_wait_deadline_s = 5.0

let test_live_probe_records_then_reports_cancelled () =
  Eio_main.run
  @@ fun env ->
  let t = Scheduler_lag.create ~interval_s:0.005 ~window:100 () in
  let mono_clock = Eio.Stdenv.mono_clock env in
  let clock = Eio.Stdenv.clock env in
  Eio.Fiber.first
    (fun () ->
      Eio.Switch.run (fun sw ->
        Scheduler_lag.start ~sw ~mono_clock t;
        check
          bool
          "running once started"
          true
          (has_field (Scheduler_lag.to_fields t) "probe" (`String "running"));
        Eio.Fiber.await_cancel ()))
    (fun () ->
      let deadline = Eio.Time.now clock +. live_probe_wait_deadline_s in
      let rec wait () =
        match Scheduler_lag.summarize t with
        | Some s when s.samples >= 3 -> ()
        | Some _ | None ->
          if Eio.Time.now clock < deadline
          then begin
            Eio.Time.sleep clock 0.01;
            wait ()
          end
          else fail "the probe recorded fewer than three samples before the deadline"
      in
      wait ());
  check
    bool
    "cancelled once the switch is gone"
    true
    (has_field (Scheduler_lag.to_fields t) "probe" (`String "cancelled"))
;;

let test_lag_percentiles_and_to_fields () =
  let t = Scheduler_lag.create ~interval_s:0.020 ~window:16 () in
  List.iter
    (Scheduler_lag.For_testing.record_lag_ms t)
    [ 1.0; 2.0; 5.0; 10.0; 20.0; 55.0; 120.0; 250.0 ];
  let lag = Scheduler_lag.compute_lag_percentiles t in
  check int "samples" 8 lag.samples;
  check (float 1e-6) "p50_ms" 10.0 lag.p50_ms;
  check (float 1e-6) "p95_ms" 250.0 lag.p95_ms;
  check (float 1e-6) "p99_ms" 250.0 lag.p99_ms;
  check (float 1e-6) "max_ms" 250.0 lag.max_ms;
  check int "over_50ms_count" 3 lag.over_50ms_count;
  check int "over_200ms_count" 1 lag.over_200ms_count;
  let fields = Scheduler_lag.to_fields t in
  check bool "no duplicate gc in scheduler fields" false
    (List.mem_assoc "gc" fields);
  (match List.assoc_opt "lag" fields with
   | Some (`Assoc lag_fields) ->
     check bool "json lag.samples = 8" true
       (has_field lag_fields "samples" (`Int 8));
     check bool "json lag.over_50ms_count = 3" true
       (has_field lag_fields "over_50ms_count" (`Int 3));
     check bool "json lag.over_200ms_count = 1" true
       (has_field lag_fields "over_200ms_count" (`Int 1))
   | _ -> fail "expected lag object in to_fields")
;;

let () =
  run
    "scheduler_lag"
    [ ( "ring"
      , [ test_case "percentiles" `Quick test_percentiles_over_recorded_samples
        ; test_case "window" `Quick test_ring_keeps_only_the_window
        ; test_case "same ranks as a full sort" `Quick test_percentiles_match_a_full_sort
        ; test_case "valid measurements survive" `Quick test_valid_measurements_keep_their_place
        ; test_case "empty" `Quick test_empty_ring_has_no_percentiles
        ; test_case "the serving ring is apart from the main one" `Quick test_serving_ring_is_apart_from_the_main_one
        ; test_case "shape" `Quick test_invalid_shape_is_refused
        ] )
    ; ( "probe"
      , [ test_case "actual sleep deadline" `Quick test_probe_measures_from_the_scheduled_deadline
        ; test_case "live" `Quick test_live_probe_records_then_reports_cancelled
        ; test_case "lag percentiles and to_fields" `Quick
            test_lag_percentiles_and_to_fields
        ] )
    ]
;;
