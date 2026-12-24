(* How a freed slot is shared between admission classes. One slot is
   held while the waiters queue in a stated order; releasing it lets each
   waiter run in turn, record itself and give the slot back, so the record
   is the order the scheduler granted. The mock backend runs every fiber
   until it blocks, so the queue order is the fork order. *)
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

(* Grants the slot to [waiters] after they have all queued behind a holder
   and returns the order they ran in. *)
let grant_order ~priority_run_limit waiters =
  Eio_mock.Backend.run
  @@ fun () ->
  let scheduler = Slot_scheduler.create ~max_slots:1 ~priority_run_limit in
  let granted = ref [] in
  (* The switch returns once every waiter has run and given its slot back. *)
  Eio.Switch.run (fun sw ->
    let release, resolve_release = Eio.Promise.create () in
    Eio.Fiber.fork ~sw (fun () ->
      Slot_scheduler.with_permit ~admission_class:Standard scheduler (fun () ->
        Eio.Promise.await release));
    List.iter
      (fun label ->
         Eio.Fiber.fork ~sw (fun () ->
           Slot_scheduler.with_permit
             ~admission_class:(label_class label)
             scheduler
             (fun () -> granted := label :: !granted)))
      waiters;
    check
      int
      "every waiter queued behind the holder"
      (List.length waiters)
      (Slot_scheduler.snapshot scheduler).queue_length;
    Eio.Promise.resolve resolve_release ());
  let snapshot = Slot_scheduler.snapshot scheduler in
  check int "every slot came back" 0 snapshot.active;
  check int "nobody is left in the queue" 0 snapshot.queue_length;
  List.rev !granted
;;

let test_without_a_limit_strict_class_ordering_applies () =
  check
    (list string)
    "strict priority > standard > background arrival order"
    [ "P1"; "P2"; "S1"; "S2"; "B1"; "B2" ]
    (grant_order ~priority_run_limit:None [ "B1"; "S1"; "P1"; "S2"; "B2"; "P2" ])
;;

let test_background_does_not_erase_priority_debt_to_standard () =
  check
    (list string)
    "background interrupts priority grants without resetting standard's turn"
    [ "P1"; "P2"; "B1"; "S1"; "P3"; "B2"; "P4"; "S2"; "B3"; "P5"; "P6"; "S3" ]
    (grant_order
       ~priority_run_limit:(Some 2)
       [ "S1"; "S2"; "S3"; "P1"; "P2"; "P3"; "P4"; "P5"; "P6"; "B1"; "B2"; "B3" ])
;;

let test_a_priority_waiter_that_left_is_skipped () =
  Eio_mock.Backend.run
  @@ fun () ->
  let clock = Eio_mock.Clock.make () in
  Eio_mock.Clock.set_time clock 0.0;
  let scheduler = Slot_scheduler.create ~max_slots:1 ~priority_run_limit:(Some 1) in
  let granted = ref [] in
  (Eio.Switch.run
   @@ fun sw ->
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
  enqueue "S1";
  let leaving =
    Eio.Fiber.fork_promise ~sw (fun () ->
      Slot_scheduler.with_permit_until
        ~clock
        ~deadline_at:1.0
        ~admission_class:Priority
        scheduler
        (fun () -> fail "the expired waiter must not run"))
  in
  enqueue "P2";
  Eio_mock.Clock.set_time clock 1.0;
  (match Eio.Promise.await_exn leaving with
   | Error `Permit_wait_expired -> ()
   | Ok () -> fail "the waiter reported a slot it could not have been granted");
  check int "the expired waiter left its queue" 2 (Slot_scheduler.snapshot scheduler).queue_length;
  Eio.Promise.resolve resolve_release ());
  check int "every slot came back" 0 (Slot_scheduler.snapshot scheduler).active;
  check
    (list string)
    "the remaining priority waiter goes first, then standard"
    [ "P2"; "S1" ]
    (List.rev !granted)
;;

(* Lets every runnable fiber run until it blocks. *)
let settle () =
  for _ = 1 to 20 do
    Eio.Fiber.yield ()
  done
;;

(* Random arrivals, releases and clock steps over one to three slots, with
   and without a run limit, some waiters bounded by a deadline. However the
   steps interleave: no more than [max_slots] waiters hold a slot at once;
   every waiter is either granted once or expired, never both; within a
   class the granted waiters are granted in arrival order; and once every
   holder lets go, every slot is back and nobody is queued. *)
let test_random_interleavings_never_leak_or_overfill () =
  let rng = Random.State.make [| 41316 |] in
  for case = 1 to 300 do
    Eio_mock.Backend.run
    @@ fun () ->
    let clock = Eio_mock.Clock.make () in
    Eio_mock.Clock.set_time clock 0.0;
    let max_slots = 1 + Random.State.int rng 3 in
    let priority_run_limit =
      if Random.State.bool rng then None else Some (1 + Random.State.int rng 3)
    in
    let scheduler = Slot_scheduler.create ~max_slots ~priority_run_limit in
    let now = ref 0.0 in
    let held = ref 0
    and most_held = ref 0 in
    let holding = ref [] in
    let arrived = ref []
    and granted = ref []
    and expired = ref [] in
    let case_name = Printf.sprintf "case %d (max_slots %d)" case max_slots in
    Eio.Switch.run (fun sw ->
      let arrive index =
        let admission_class : Admission_class.t =
          match Random.State.int rng 3 with
          | 0 -> Priority
          | 1 -> Standard
          | _ -> Background
        in
        let label =
          Printf.sprintf
            "%c%d"
            (match admission_class with
             | Priority -> 'P'
             | Standard -> 'S'
             | Background -> 'B')
            index
        in
        arrived := label :: !arrived;
        let release, resolve = Eio.Promise.create () in
        let body () =
          incr held;
          most_held := max !most_held !held;
          granted := label :: !granted;
          holding := (label, resolve) :: !holding;
          Eio.Promise.await release;
          decr held
        in
        let deadline =
          if Random.State.int rng 3 = 0
          then Some (!now +. float_of_int (1 + Random.State.int rng 3))
          else None
        in
        Eio.Fiber.fork ~sw (fun () ->
          match deadline with
          | None -> Slot_scheduler.with_permit ~admission_class scheduler body
          | Some deadline_at ->
            (match
               Slot_scheduler.with_permit_until
                 ~clock
                 ~deadline_at
                 ~admission_class
                 scheduler
                 body
             with
             | Ok () -> ()
             | Error `Permit_wait_expired -> expired := label :: !expired))
      in
      let release_one () =
        match !holding with
        | [] -> ()
        | holders ->
          let label, resolve =
            List.nth holders (Random.State.int rng (List.length holders))
          in
          holding := List.filter (fun (other, _) -> other <> label) !holding;
          Eio.Promise.resolve resolve ()
      in
      let advance_clock seconds =
        now := !now +. seconds;
        Eio_mock.Clock.set_time clock !now
      in
      for index = 1 to 12 do
        (match Random.State.int rng 3 with
         | 0 -> arrive index
         | 1 -> release_one ()
         | _ -> advance_clock 1.0);
        settle ();
        if !held > max_slots
        then failf "%s: %d holders at once" case_name !held
      done;
      let rec drain rounds =
        if rounds = 0
        then failf "%s: the queue did not drain" case_name
        else if !holding = [] && (Slot_scheduler.snapshot scheduler).queue_length = 0
        then ()
        else (
          List.iter (fun (_, resolve) -> Eio.Promise.resolve resolve ()) !holding;
          holding := [];
          advance_clock 10.0;
          settle ();
          drain (rounds - 1))
      in
      drain 100);
    check bool (case_name ^ ": never more holders than slots") true (!most_held <= max_slots);
    List.iter
      (fun label ->
         let was_granted = List.mem label !granted in
         let was_expired = List.mem label !expired in
         if was_granted = was_expired
         then failf "%s: %s granted=%b expired=%b" case_name label was_granted was_expired)
      !arrived;
    let in_class c labels = List.filter (fun label -> label_class label = c) labels in
    let granted_in_arrival_order =
      List.filter (fun label -> List.mem label !granted) (List.rev !arrived)
    in
    List.iter
      (fun c ->
         check
           (list string)
           (case_name ^ ": arrival order within " ^ Admission_class.to_string c)
           (in_class c granted_in_arrival_order)
           (in_class c (List.rev !granted)))
      [ Admission_class.Priority; Admission_class.Standard; Admission_class.Background ];
    let snapshot = Slot_scheduler.snapshot scheduler in
    check int (case_name ^ ": every slot came back") 0 snapshot.active;
    check int (case_name ^ ": nobody is left queued") 0 snapshot.queue_length
  done
;;

let test_a_run_limit_below_one_is_refused () =
  match Slot_scheduler.create ~max_slots:1 ~priority_run_limit:(Some 0) with
  | (_ : Slot_scheduler.t) -> fail "a run limit of zero was accepted"
  | exception Invalid_argument _ -> ()
;;

let () =
  run
    "slot_scheduler_priority"
    [ ( "grant order"
      , [ test_case
            "without a limit strict class ordering applies"
            `Quick
            test_without_a_limit_strict_class_ordering_applies
        ; test_case
            "background preserves priority debt to standard"
            `Quick
            test_background_does_not_erase_priority_debt_to_standard
        ; test_case
            "a priority waiter that left is skipped"
            `Quick
            test_a_priority_waiter_that_left_is_skipped
        ; test_case
            "random interleavings never leak or overfill"
            `Quick
            test_random_interleavings_never_leak_or_overfill
        ; test_case
            "a run limit below one is refused"
            `Quick
            test_a_run_limit_below_one_is_refused
        ] )
    ]
;;
