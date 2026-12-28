open Alcotest

module Read = Change_driven_read

let timeout_s = 2.0
let retry_s = Server_observation_retry.initial_delay_s
let no_deadline _ = None

(* Runs one worker over a clock that starts at 0 and ends with [check_worker]. *)
let with_worker ?(spacing_s = 0.0) ?(timeout_s = timeout_s) ?(on_failure = ignore)
    ~next_deadline ~read ~on_result check_worker =
  Eio_mock.Backend.run (fun () ->
    let clock = Eio_mock.Clock.make () in
    Eio_mock.Clock.set_time clock 0.0;
    let changes = Change_signal.create () in
    let failures = Eio.Stream.create 8 in
    Eio.Switch.run (fun sw ->
      Read.start ~sw ~clock ~label:"test read" ~timeout_s ~spacing_s ~changes ~next_deadline
        ~on_failure:(fun failure ->
          Eio.Stream.add failures failure;
          on_failure failure)
        ~read:(fun () -> read clock) ~on_result;
      check_worker ~clock ~changes ~failures))
;;

(* Lets every fiber that can run do so. The mock clock stands still. *)
let settle () = for _ = 1 to 20 do Eio.Fiber.yield () done

let assert_settled clock =
  settle ();
  check bool "a settled read owns no timer" false (Eio_mock.Clock.try_advance clock)
;;

let test_a_signal_is_one_change () =
  Eio_mock.Backend.run (fun () ->
    let changes = Change_signal.create () in
    for _ = 1 to 3 do Change_signal.announce changes done;
    Change_signal.await changes;
    let waits =
      Eio.Fiber.first
        (fun () -> Change_signal.await changes; false)
        (fun () -> Eio.Fiber.yield (); true)
    in
    check bool "three announcements before the wait are one change" true waits;
    Domain.join (Domain.spawn (fun () -> Change_signal.announce changes));
    Change_signal.await changes;
    Change_signal.announce changes;
    Change_signal.clear changes;
    let waits =
      Eio.Fiber.first
        (fun () -> Change_signal.await changes; false)
        (fun () -> Eio.Fiber.yield (); true)
    in
    check bool "a cleared change is not waited for again" true waits)
;;

let test_time_alone_reads_nothing () =
  let reads = ref 0 and results = Eio.Stream.create 8 in
  with_worker ~next_deadline:no_deadline
    ~read:(fun _ -> incr reads; !reads)
    ~on_result:(Eio.Stream.add results)
    (fun ~clock ~changes ~failures ->
      check int "the first read" 1 (Eio.Stream.take results);
      assert_settled clock;
      Eio_mock.Clock.set_time clock 1000.0;
      settle ();
      check int "time alone reads nothing" 1 !reads;
      Change_signal.announce changes;
      check int "a change is read" 2 (Eio.Stream.take results);
      assert_settled clock;
      check int "no read failed" 0 (Eio.Stream.length failures))
;;

let test_changes_during_a_read_are_one_more_read () =
  let release, finish = Eio.Promise.create () in
  let started, mark_started = Eio.Promise.create () in
  let reads = ref 0 and results = Eio.Stream.create 8 in
  with_worker ~next_deadline:no_deadline
    ~read:(fun _ ->
      incr reads;
      if !reads = 1 then (
        Eio.Promise.resolve mark_started ();
        Eio.Promise.await release);
      !reads)
    ~on_result:(Eio.Stream.add results)
    (fun ~clock ~changes ~failures:_ ->
      Eio.Promise.await started;
      for _ = 1 to 20 do Change_signal.announce changes; settle () done;
      check int "reads never overlap" 1 !reads;
      Eio.Promise.resolve finish ();
      check int "the running read keeps its result" 1 (Eio.Stream.take results);
      check int "the changes are read once" 2 (Eio.Stream.take results);
      assert_settled clock;
      check int "and only once" 2 !reads)
;;

exception Failure_callback_bug

(* A callback that raises must not fail the worker's switch. *)
let test_a_failed_read_is_retried () =
  let reads = ref 0 and results = Eio.Stream.create 8 in
  with_worker ~next_deadline:no_deadline
    ~on_failure:(fun _ -> raise Failure_callback_bug)
    ~read:(fun _ -> incr reads; if !reads < 3 then failwith "not yet"; !reads)
    ~on_result:(Eio.Stream.add results)
    (fun ~clock ~changes:_ ~failures ->
      let failed () =
        match Eio.Stream.take failures with
        | Read.Raised (Failure detail) -> check string "the failure is told" "not yet" detail
        | Read.Raised _ | Read.Timed_out _ -> fail "another failure was told"
      in
      let advance () =
        settle ();
        check bool "a failed read holds a retry" true (Eio_mock.Clock.try_advance clock)
      in
      failed (); advance ();
      failed (); advance ();
      check int "the source is read again until it answers" 3 (Eio.Stream.take results);
      check (float 0.001) "each failure in a row waits longer"
        (retry_s +. Server_observation_retry.next_delay_s retry_s)
        (Eio.Time.now clock);
      assert_settled clock)
;;

let test_a_read_past_its_bound_is_cancelled_and_retried () =
  let reads = ref 0 and retired = ref false and results = Eio.Stream.create 8 in
  with_worker ~next_deadline:no_deadline
    ~read:(fun _ ->
      incr reads;
      if !reads = 1 then
        Fun.protect ~finally:(fun () -> retired := true) Eio.Fiber.await_cancel;
      !reads)
    ~on_result:(Eio.Stream.add results)
    (fun ~clock ~changes:_ ~failures ->
      settle ();
      check bool "the first read has a bound" true (Eio_mock.Clock.try_advance clock);
      (match Eio.Stream.take failures with
       | Read.Timed_out { after_s } -> check (float 0.0) "the bound is told" timeout_s after_s
       | Read.Raised exn -> fail (Printexc.to_string exn));
      check bool "the read ended before the failure was told" true !retired;
      settle ();
      check bool "the retry has its time" true (Eio_mock.Clock.try_advance clock);
      check int "and reads the source" 2 (Eio.Stream.take results);
      assert_settled clock)
;;

let test_the_switch_ends_the_worker () =
  let retired = ref false in
  let started, mark_started = Eio.Promise.create () in
  with_worker ~next_deadline:no_deadline
    ~read:(fun _ ->
      Fun.protect ~finally:(fun () -> retired := true) (fun () ->
        Eio.Promise.resolve mark_started ();
        Eio.Fiber.await_cancel ()))
    ~on_result:(fun () -> fail "a cancelled read gave a result")
    (fun ~clock:_ ~changes:_ ~failures:_ -> Eio.Promise.await started);
  check bool "the pending read ended with the switch" true !retired
;;

(* What a read at a clock time says until [deadline]. *)
let until deadline observed = if observed < deadline then Some deadline else None

let test_a_deadline_is_read_once () =
  let reads = ref 0 and results = Eio.Stream.create 8 in
  with_worker ~next_deadline:(until 30.0)
    ~read:(fun clock -> incr reads; Eio.Time.now clock)
    ~on_result:(Eio.Stream.add results)
    (fun ~clock ~changes ~failures:_ ->
      check (float 0.0) "the first read" 0.0 (Eio.Stream.take results);
      settle ();
      check bool "the deadline has its time" true (Eio_mock.Clock.try_advance clock);
      check (float 0.0) "the source is read at its deadline" 30.0 (Eio.Stream.take results);
      assert_settled clock;
      Change_signal.announce changes;
      check (float 0.0) "a later change is read" 30.0 (Eio.Stream.take results);
      assert_settled clock;
      check int "three reads" 3 !reads)
;;

let test_a_deadline_passed_during_the_read_is_still_read () =
  let reads = ref 0 and results = Eio.Stream.create 8 in
  with_worker ~next_deadline:(until 30.0) ~timeout_s:100.0
    ~read:(fun clock ->
      incr reads;
      let observed = Eio.Time.now clock in
      if !reads = 1 then Eio.Time.sleep clock 40.0;
      observed)
    ~on_result:(Eio.Stream.add results)
    (fun ~clock ~changes:_ ~failures:_ ->
      settle ();
      check bool "the first read takes until 40" true (Eio_mock.Clock.try_advance clock);
      check (float 0.0) "it keeps its result" 0.0 (Eio.Stream.take results);
      check (float 0.0) "and the deadline it passed is read" 40.0 (Eio.Stream.take results);
      assert_settled clock;
      check int "two reads" 2 !reads)
;;

(* [on_result] can keep a value and still report that part of it is unread. *)
let test_a_deadline_comes_before_a_later_retry () =
  let deadline = retry_s /. 2.0 and results = Eio.Stream.create 8 in
  with_worker ~next_deadline:(until deadline)
    ~read:Eio.Time.now
    ~on_result:(fun observed ->
      Eio.Stream.add results observed;
      if observed < deadline then raise Exit)
    (fun ~clock ~changes:_ ~failures ->
      check (float 0.0) "the first value" 0.0 (Eio.Stream.take results);
      (match Eio.Stream.take failures with
       | Read.Raised Exit -> ()
       | Read.Raised _ | Read.Timed_out _ -> fail "another failure was told");
      settle ();
      check bool "a wait is held" true (Eio_mock.Clock.try_advance clock);
      check (float 0.0) "the deadline the value named comes first" deadline
        (Eio.Stream.take results);
      assert_settled clock)
;;

let spacing_s = 10.0

(* The first change is read at once, and the changes after it wait out the
   spacing it opens. *)
let with_spaced_worker ?(next_deadline = no_deadline) check_worker =
  let reads = ref 0 and results = Eio.Stream.create 8 in
  with_worker ~spacing_s ~next_deadline
    ~read:(fun clock -> incr reads; Eio.Time.now clock)
    ~on_result:(Eio.Stream.add results)
    (fun ~clock ~changes ~failures:_ ->
      check (float 0.0) "the first read" 0.0 (Eio.Stream.take results);
      Eio_mock.Clock.set_time clock 1.0;
      Change_signal.announce changes;
      check (float 0.0) "the first change is read at once" 1.0 (Eio.Stream.take results);
      check_worker ~clock ~changes ~results ~reads)
;;

let test_a_burst_is_one_read_per_spacing () =
  with_spaced_worker (fun ~clock ~changes ~results ~reads ->
    assert_settled clock;
    for window = 1 to 3 do
      let previous_read = 1.0 +. (spacing_s *. float_of_int (window - 1)) in
      Eio_mock.Clock.set_time clock (previous_read +. 1.0);
      for _ = 1 to 5 do
        Change_signal.announce changes;
        settle ()
      done;
      check int "changes inside the spacing start no read" (window + 1) !reads;
      check bool "their read has its time" true (Eio_mock.Clock.try_advance clock);
      check (float 0.0) "one read answers them when the spacing has passed"
        (previous_read +. spacing_s) (Eio.Stream.take results);
      assert_settled clock;
      check int "the burst cost one read" (window + 2) !reads
    done)
;;

let test_a_change_after_the_spacing_is_read_at_once () =
  with_spaced_worker (fun ~clock ~changes ~results ~reads ->
    assert_settled clock;
    let quiet_until = 1.0 +. (spacing_s *. 2.5) in
    Eio_mock.Clock.set_time clock quiet_until;
    Change_signal.announce changes;
    check (float 0.0) "with no timer" quiet_until (Eio.Stream.take results);
    assert_settled clock;
    check int "two changes, two reads" 3 !reads)
;;

let test_a_deadline_inside_the_spacing_keeps_its_time () =
  let deadline = spacing_s *. 0.4 in
  with_spaced_worker ~next_deadline:(until deadline)
    (fun ~clock ~changes ~results ~reads ->
      Eio_mock.Clock.set_time clock 2.0;
      Change_signal.announce changes;
      settle ();
      check int "a change inside the spacing starts no read" 2 !reads;
      check bool "the deadline still has its time" true (Eio_mock.Clock.try_advance clock);
      check (float 0.0) "and is not moved to the end of the spacing" deadline
        (Eio.Stream.take results);
      assert_settled clock;
      check int "that read also answers the change" 3 !reads)
;;

(* The look at 0 ends after the row it found has left. *)
let test_a_row_that_left_during_the_look_is_announced () =
  Eio_mock.Backend.run (fun () ->
    let clock = Eio_mock.Clock.make () in
    Eio_mock.Clock.set_time clock 0.0;
    let kept_rows = Change_signal.create () and announced = Eio.Stream.create 8 in
    let edges = [ 10.0; 30.0 ] and looks = ref 0 in
    Eio.Switch.run (fun sw ->
      Server_window_edges.announce_leaving ~sw ~clock ~label:"test window" ~kept_rows
        ~next_edge:(fun ~now ->
          incr looks;
          if !looks = 1 then Eio.Time.sleep clock 20.0;
          List.find_opt (fun edge -> edge > now) edges)
        ~announce:(fun () -> Eio.Stream.add announced (Eio.Time.now clock));
      settle ();
      check bool "the first look takes until 20" true (Eio_mock.Clock.try_advance clock);
      check (float 0.0) "the row that left meanwhile is announced" 20.0
        (Eio.Stream.take announced);
      settle ();
      Change_signal.announce kept_rows;
      settle ();
      check int "a kept row that leaves later is no announcement" 0
        (Eio.Stream.length announced);
      check bool "the next row has its time" true (Eio_mock.Clock.try_advance clock);
      check (float 0.0) "and is announced when it leaves" 30.0 (Eio.Stream.take announced);
      assert_settled clock))
;;

let () =
  run "change-driven read"
    [ "signal", [ test_case "announcements before a wait are one change" `Quick test_a_signal_is_one_change ]
    ; ( "reads"
      , [ test_case "time alone reads nothing" `Quick test_time_alone_reads_nothing
        ; test_case "changes during a read are one more read" `Quick
            test_changes_during_a_read_are_one_more_read
        ; test_case "a failed read is retried" `Quick test_a_failed_read_is_retried
        ; test_case "a read past its bound is cancelled and retried" `Quick
            test_a_read_past_its_bound_is_cancelled_and_retried
        ; test_case "the switch ends the worker" `Quick test_the_switch_ends_the_worker
        ] )
    ; ( "deadline"
      , [ test_case "a deadline is read once" `Quick test_a_deadline_is_read_once
        ; test_case "a deadline passed during the read is still read" `Quick
            test_a_deadline_passed_during_the_read_is_still_read
        ; test_case "a deadline comes before a later retry" `Quick
            test_a_deadline_comes_before_a_later_retry
        ] )
    ; ( "spacing"
      , [ test_case "a burst is one read per spacing" `Quick test_a_burst_is_one_read_per_spacing
        ; test_case "a change after the spacing is read at once" `Quick
            test_a_change_after_the_spacing_is_read_at_once
        ; test_case "a deadline inside the spacing keeps its time" `Quick
            test_a_deadline_inside_the_spacing_keeps_its_time
        ] )
    ; ( "window"
      , [ test_case "a row that left during the look is announced" `Quick
            test_a_row_that_left_during_the_look_is_announced
        ] )
    ]
;;
