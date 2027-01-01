(* Changing a scheduler's allowance while one slot is held and waiters
   queue behind it. The mock backend runs every fiber until it blocks, so
   the queue order is the fork order and a woken waiter has run by the time
   the forking fiber is scheduled again. *)
open Alcotest
module Slot_scheduler = Llm_provider.Slot_scheduler
module Admission_class = Llm_provider.Admission_class

let label_class label : Admission_class.t =
  match label.[0] with
  | 'P' -> Priority
  | 'S' -> Standard
  | 'B' -> Background
  | _ -> invalid_arg ("waiter label must start with P, S or B: " ^ label)
;;

let check_counts scheduler ~what ~active ~queued =
  let snapshot = Slot_scheduler.snapshot scheduler in
  check int (what ^ ": slots held") active snapshot.active;
  check int (what ^ ": waiters queued") queued snapshot.queue_length
;;

(* One slot is held while [before] queue; [change] runs, then [after]
   queue; then the holder gives its slot back. Returns the order the
   waiters ran in. *)
let grant_order ~priority_run_limit ~before ~change ~after =
  Eio_mock.Backend.run
  @@ fun () ->
  let scheduler = Slot_scheduler.create ~max_slots:1 ~priority_run_limit in
  let granted = ref [] in
  Eio.Switch.run (fun sw ->
    let release, resolve_release = Eio.Promise.create () in
    Eio.Fiber.fork ~sw (fun () ->
      Slot_scheduler.with_permit ~admission_class:Standard scheduler (fun () ->
        Eio.Promise.await release));
    let enqueue label =
      Eio.Fiber.fork ~sw (fun () ->
        Slot_scheduler.with_permit
          ~admission_class:(label_class label)
          scheduler
          (fun () -> granted := label :: !granted))
    in
    List.iter enqueue before;
    change scheduler;
    List.iter enqueue after;
    check_counts
      scheduler
      ~what:"before the holder returns"
      ~active:1
      ~queued:(List.length before + List.length after);
    Eio.Promise.resolve resolve_release ());
  check_counts scheduler ~what:"after every waiter ran" ~active:0 ~queued:0;
  List.rev !granted
;;

let test_raising_the_permits_grants_waiters_at_once () =
  Eio_mock.Backend.run
  @@ fun () ->
  let scheduler = Slot_scheduler.create ~max_slots:1 ~priority_run_limit:None in
  let granted = ref [] in
  Eio.Switch.run (fun sw ->
    let release, resolve_release = Eio.Promise.create () in
    let hold label =
      Eio.Fiber.fork ~sw (fun () ->
        Slot_scheduler.with_permit ~admission_class:Standard scheduler (fun () ->
          granted := label :: !granted;
          Eio.Promise.await release))
    in
    List.iter hold [ "holder"; "S1"; "S2"; "S3" ];
    check_counts scheduler ~what:"one permit" ~active:1 ~queued:3;
    Slot_scheduler.reconfigure scheduler ~max_slots:3 ~priority_run_limit:None;
    check_counts scheduler ~what:"three permits" ~active:3 ~queued:1;
    Eio.Fiber.yield ();
    check
      (list string)
      "the two oldest waiters ran without a slot coming back"
      [ "holder"; "S1"; "S2" ]
      (List.rev !granted);
    Eio.Promise.resolve resolve_release ());
  check_counts scheduler ~what:"after every holder returned" ~active:0 ~queued:0
;;

let test_lowering_the_permits_waits_for_holders_to_return () =
  Eio_mock.Backend.run
  @@ fun () ->
  let scheduler = Slot_scheduler.create ~max_slots:2 ~priority_run_limit:None in
  let waiter_ran = ref false in
  Eio.Switch.run (fun sw ->
    let release_a, resolve_a = Eio.Promise.create () in
    let release_b, resolve_b = Eio.Promise.create () in
    let hold release =
      Eio.Fiber.fork ~sw (fun () ->
        Slot_scheduler.with_permit ~admission_class:Standard scheduler (fun () ->
          Eio.Promise.await release))
    in
    hold release_a;
    hold release_b;
    Eio.Fiber.fork ~sw (fun () ->
      Slot_scheduler.with_permit ~admission_class:Standard scheduler (fun () ->
        waiter_ran := true));
    Slot_scheduler.reconfigure scheduler ~max_slots:1 ~priority_run_limit:None;
    let snapshot = Slot_scheduler.snapshot scheduler in
    check int "nothing is taken back from a holder" 2 snapshot.active;
    check int "no slot is reported free" 0 snapshot.available;
    Eio.Promise.resolve resolve_a ();
    Eio.Fiber.yield ();
    check bool "the returned slot is not handed on above the new count" false !waiter_ran;
    check_counts scheduler ~what:"one holder left" ~active:1 ~queued:1;
    Eio.Promise.resolve resolve_b ();
    (* The holder returns its slot on this yield; the waiter runs on the next. *)
    Eio.Fiber.yield ();
    check_counts scheduler ~what:"the last holder's slot goes to the waiter" ~active:1 ~queued:0;
    Eio.Fiber.yield ();
    check bool "the waiter ran" true !waiter_ran);
  check_counts scheduler ~what:"after every holder returned" ~active:0 ~queued:0
;;

let test_removing_the_limit_grants_the_waiting_priority_first () =
  (* Without a run limit, strict Priority > Standard > Background applies
     across all waiters in their class queues. *)
  check
    (list string)
    "strict priority then standard arrival order"
    [ "P1"; "P2"; "P3"; "S1" ]
    (grant_order
       ~priority_run_limit:(Some 1)
       ~before:[ "S1"; "P1"; "P2" ]
       ~change:(fun scheduler ->
         Slot_scheduler.reconfigure scheduler ~max_slots:1 ~priority_run_limit:None)
       ~after:[ "P3" ])
;;

let test_adding_a_limit_applies_to_requests_queued_after_it () =
  (* All waiters keep their class queues across reconfiguration. *)
  check
    (list string)
    "priority runs up to the limit before yielding to waiting standard"
    [ "P1"; "S1"; "P2" ]
    (grant_order
       ~priority_run_limit:None
       ~before:[ "S1"; "P1" ]
       ~change:(fun scheduler ->
         Slot_scheduler.reconfigure scheduler ~max_slots:1 ~priority_run_limit:(Some 1))
       ~after:[ "P2" ])
;;

let test_removing_the_limit_drains_old_background_before_the_shared_fifo () =
  check
    (list string)
    "strict Priority > Standard > Background arrival order"
    [ "P1"; "P2"; "P3"; "S1"; "B1"; "B2"; "B3" ]
    (grant_order
       ~priority_run_limit:(Some 1)
       ~before:[ "B1"; "S1"; "P1"; "B2"; "P2" ]
       ~change:(fun scheduler ->
         Slot_scheduler.reconfigure scheduler ~max_slots:1 ~priority_run_limit:None)
       ~after:[ "P3"; "B3" ])
;;

let test_adding_the_limit_keeps_old_background_in_its_original_fifo () =
  check
    (list string)
    "bounded service grants background after each foreground limit while draining classes in order"
    [ "P1"; "B1"; "S1"; "B2"; "P2" ]
    (grant_order
       ~priority_run_limit:None
       ~before:[ "B1"; "P1"; "S1" ]
       ~change:(fun scheduler ->
         Slot_scheduler.reconfigure scheduler ~max_slots:1 ~priority_run_limit:(Some 1))
       ~after:[ "B2"; "P2" ])
;;

let test_background_cancel_and_expiry_leave_original_queue_after_reconfigure () =
  Eio_mock.Backend.run
  @@ fun () ->
  let clock = Eio_mock.Clock.make () in
  Eio_mock.Clock.set_time clock 0.0;
  let scheduler = Slot_scheduler.create ~max_slots:1 ~priority_run_limit:(Some 1) in
  let granted = ref [] in
  Eio.Switch.run (fun sw ->
    let release, resolve_release = Eio.Promise.create () in
    Eio.Fiber.fork ~sw (fun () ->
      Slot_scheduler.with_permit ~admission_class:Standard scheduler (fun () ->
        Eio.Promise.await release));
    let stop, resolve_stop = Eio.Promise.create () in
    let cancelled =
      Eio.Fiber.fork_promise ~sw (fun () ->
        Eio.Fiber.first
          (fun () ->
             Slot_scheduler.with_permit ~admission_class:Background scheduler (fun () ->
               fail "cancelled background waiter ran"))
          (fun () -> Eio.Promise.await stop))
    in
    let expired =
      Eio.Fiber.fork_promise ~sw (fun () ->
        Slot_scheduler.with_permit_until ~clock ~deadline_at:1.0
          ~admission_class:Background scheduler (fun () ->
            fail "expired background waiter ran"))
    in
    let enqueue label =
      Eio.Fiber.fork ~sw (fun () ->
        Slot_scheduler.with_permit ~admission_class:(label_class label) scheduler (fun () ->
          granted := label :: !granted))
    in
    enqueue "B1";
    enqueue "S1";
    Slot_scheduler.reconfigure scheduler ~max_slots:1 ~priority_run_limit:None;
    enqueue "B2";
    check_counts scheduler ~what:"after limit removal" ~active:1 ~queued:5;
    Eio.Promise.resolve resolve_stop ();
    Eio.Promise.await_exn cancelled;
    Eio_mock.Clock.set_time clock 1.0;
    (match Eio.Promise.await_exn expired with
     | Error `Permit_wait_expired -> ()
     | Ok () -> fail "expired background waiter received a slot");
    check_counts scheduler ~what:"both departed from their original queue" ~active:1 ~queued:3;
    Eio.Promise.resolve resolve_release ());
  check_counts scheduler ~what:"all slots returned" ~active:0 ~queued:0;
  check (list string) "remaining waiters follow strict Standard > Background order"
    [ "S1"; "B1"; "B2" ] (List.rev !granted)
;;

let test_an_invalid_allowance_is_refused_and_changes_nothing () =
  let scheduler = Slot_scheduler.create ~max_slots:2 ~priority_run_limit:None in
  let refused ~max_slots ~priority_run_limit =
    match Slot_scheduler.reconfigure scheduler ~max_slots ~priority_run_limit with
    | () -> failf "max_slots %d was accepted" max_slots
    | exception Invalid_argument _ -> ()
  in
  refused ~max_slots:0 ~priority_run_limit:None;
  refused ~max_slots:3 ~priority_run_limit:(Some 0);
  check int "the permit count is unchanged" 2 (Slot_scheduler.snapshot scheduler).max_slots
;;

(* A config load changes the allowance outside any Eio fiber. *)
let test_a_change_outside_eio_takes_effect () =
  let scheduler = Slot_scheduler.create ~max_slots:1 ~priority_run_limit:None in
  Slot_scheduler.reconfigure scheduler ~max_slots:4 ~priority_run_limit:(Some 2);
  check int "the new permit count" 4 (Slot_scheduler.snapshot scheduler).max_slots
;;

(* A cancelled head leaves its producer's place intact. Giving several
   permits at once must rotate before any of the waiters wake. *)
let test_flow_rotation_on_resize () =
  Eio_mock.Backend.run @@ fun () ->
  let module S = Slot_scheduler in
  let scheduler = S.create ~max_slots:1 ~priority_run_limit:None in
  let a = S.create_background_flow () and b = S.create_background_flow () in
  let c = S.create_background_flow () in
  let seen = ref [] in
  Eio.Switch.run (fun sw ->
    let hold, release = Eio.Promise.create () in
    let wait flow id =
      S.acquire_held ~background_flow:flow ~admission_class:Background scheduler;
      Fun.protect ~finally:(fun () -> S.release scheduler) (fun () ->
        seen := id :: !seen;
        Eio.Promise.await hold)
    in
    S.with_permit ~admission_class:Standard scheduler (fun () ->
      let cancellable flow =
        let stop, cancel = Eio.Promise.create () in
        let job = Eio.Fiber.fork_promise ~sw (fun () ->
          Eio.Fiber.first (fun () -> wait flow 0) (fun () -> Eio.Promise.await stop)) in
        fun () -> Eio.Promise.resolve cancel (); Eio.Promise.await_exn job
      in
      let enqueue flow id = Eio.Fiber.fork ~sw (fun () -> wait flow id) in
      let cancel_head = cancellable a in
      enqueue b 2;
      enqueue b 5;
      let cancel_only = cancellable c in
      enqueue a 1;
      enqueue a 4;
      cancel_head ();
      cancel_only ();
      enqueue c 3;
      check_counts scheduler ~what:"live requests" ~active:1 ~queued:5;
      S.reconfigure scheduler ~max_slots:4 ~priority_run_limit:(Some 1);
      check_counts scheduler ~what:"three simultaneous grants" ~active:4 ~queued:2;
      S.reconfigure scheduler ~max_slots:1 ~priority_run_limit:None;
      Eio.Promise.resolve release ()));
  (* The first three were granted together. Their wake order is immaterial. *)
  let granted = List.rev !seen in
  check (list int) "one per active flow" [ 1; 2; 3 ] (List.sort Int.compare (List.take 3 granted));
  check (list int) "rotation survives shrink" [ 4; 5 ] (List.drop 3 granted);
  check_counts scheduler ~what:"drained" ~active:0 ~queued:0
;;

let () =
  run
    "slot_scheduler_reconfigure"
    [ ( "reconfigure"
      , [ test_case
            "raising the permits grants waiters at once"
            `Quick
            test_raising_the_permits_grants_waiters_at_once
        ; test_case "background turns across cancellation, growth and shrink"
            `Quick test_flow_rotation_on_resize
        ; test_case
            "lowering the permits waits for holders to return"
            `Quick
            test_lowering_the_permits_waits_for_holders_to_return
        ; test_case
            "removing the limit grants the waiting priority first"
            `Quick
            test_removing_the_limit_grants_the_waiting_priority_first
        ; test_case
            "adding a limit applies to requests queued after it"
            `Quick
            test_adding_a_limit_applies_to_requests_queued_after_it
        ; test_case
            "removing a limit drains old background before shared FIFO"
            `Quick
            test_removing_the_limit_drains_old_background_before_the_shared_fifo
        ; test_case
            "adding a limit keeps old background in its original FIFO"
            `Quick
            test_adding_the_limit_keeps_old_background_in_its_original_fifo
        ; test_case
            "background cancellation and expiry keep queue ownership after reconfigure"
            `Quick
            test_background_cancel_and_expiry_leave_original_queue_after_reconfigure
        ; test_case
            "an invalid allowance is refused and changes nothing"
            `Quick
            test_an_invalid_allowance_is_refused_and_changes_nothing
        ; test_case
            "a change outside eio takes effect"
            `Quick
            test_a_change_outside_eio_takes_effect
        ] )
    ]
;;
