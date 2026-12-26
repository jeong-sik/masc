(* Slots that another process holds or counts. A process says so before its
   first scheduler, so this executable runs its cases in order. The mock
   backend runs every fiber until it blocks. *)
open Alcotest
module Slot_scheduler = Llm_provider.Slot_scheduler
module Admission_class = Llm_provider.Admission_class

let counts scheduler =
  let { Slot_scheduler.active; queue_length; _ } = Slot_scheduler.snapshot scheduler in
  active, queue_length
;;

let ask scheduler ~sw ~granted (label, admission_class) =
  Eio.Fiber.fork ~sw (fun () ->
    Slot_scheduler.with_permit ~admission_class scheduler (fun () ->
      granted := label :: !granted))
;;

let test_grants_held_back () =
  let grant = Slot_scheduler.hold_back_grants () in
  Eio_mock.Backend.run @@ fun () ->
  let scheduler = Slot_scheduler.create ~max_slots:1 ~priority_run_limit:None in
  let granted = ref [] in
  (Eio.Switch.run @@ fun sw ->
   check bool "no slot is free" false (Slot_scheduler.try_acquire scheduler);
   List.iter (ask scheduler ~sw ~granted)
     Admission_class.[ "background", Background; "one", Priority; "two", Priority ];
   (* Two processes held a slot under an allowance that was larger. *)
   Slot_scheduler.count_held scheduler;
   Slot_scheduler.count_held scheduler;
   check (pair int int) "all wait" (2, 3) (counts scheduler);
   grant ();
   Slot_scheduler.release scheduler;
   Eio.Fiber.yield ();
   check (list string) "the allowance is still full" [] !granted;
   Slot_scheduler.release scheduler);
  check (list string) "by class, and in a class as they came" [ "one"; "two"; "background" ]
    (List.rev !granted);
  check (pair int int) "nothing is left" (0, 0) (counts scheduler)
;;

let test_too_late () =
  let refused what call =
    match call () with
    | () -> failf "%s was allowed beside a scheduler of this process" what
    | exception Invalid_argument _ -> ()
  in
  refused "holding the slots elsewhere" Slot_scheduler.hold_elsewhere;
  refused "holding back the grants" (fun () ->
    let (_ : unit -> unit) = Slot_scheduler.hold_back_grants () in
    ())
;;

(* The other end by hand: what was asked, and what came back. *)
type asked =
  { answer : Slot_scheduler.answer Eio.Promise.u
  ; settle : (unit, exn) result Eio.Promise.u
  }

let by_hand () =
  let asked = ref None and left = ref 0 and given_back = ref 0 in
  let ask (_ : Admission_class.t) : Slot_scheduler.loan =
    let answer, tell = Eio.Promise.create () in
    let settled, settle = Eio.Promise.create () in
    asked := Some { answer = tell; settle };
    { answer
    ; settled
    ; leave =
        (fun () ->
          if Eio.Promise.is_resolved settled
          then `Owns_slot
          else (
            incr left;
            `Left_queue))
    }
  in
  let scheduler =
    Slot_scheduler.borrowed
      { ask; ask_free = (fun () -> true); give_back = (fun () -> incr given_back) }
  in
  scheduler, (fun () -> Option.get !asked), left, given_back
;;

let test_borrowed () =
  Eio_mock.Backend.run @@ fun () ->
  let scheduler, asked, left, given_back = by_hand () in
  let run () =
    let ran = ref false in
    let ended =
      Eio.Fiber.pair
        (fun () ->
           match
             Slot_scheduler.with_permit ~admission_class:Standard scheduler (fun () -> ran := true)
           with
           | () -> None
           | exception exn -> Some exn)
        (fun () -> ())
    in
    fst ended, !ran
  in
  let answered answer run =
    Eio.Fiber.pair run (fun () -> answer (asked ())) |> fst
  in
  let queued { answer; _ } = Eio.Promise.resolve answer Slot_scheduler.Queued in
  let ended, ran =
    answered (fun asked ->
      queued asked;
      Eio.Promise.resolve asked.settle (Ok ()))
      run
  in
  check bool "it ran under the slot that was lent" true (ran && Option.is_none ended);
  check int "and gave it back" 1 !given_back;
  let ended, ran =
    answered (fun { answer; _ } -> Eio.Promise.resolve answer (Refused Exit)) run
  in
  check bool "a refusal is raised and nothing runs" true ((not ran) && ended = Some Exit);
  check int "a refused request owns nothing" 1 !left;
  let ran = ref false in
  let cancelled ~then_ =
    let cancel = ref ignore in
    Eio.Fiber.both
      (fun () ->
         match
           Eio.Cancel.sub (fun context ->
             (cancel := fun () -> Eio.Cancel.cancel context Exit);
             Slot_scheduler.with_permit ~admission_class:Standard scheduler (fun () ->
               ran := true))
         with
         | () -> ()
         | exception Eio.Cancel.Cancelled Exit -> ())
      (fun () ->
         let asked = asked () in
         queued asked;
         Eio.Fiber.yield ();
         !cancel ();
         then_ asked)
  in
  cancelled ~then_:ignore;
  check int "a cancelled request leaves the line" 2 !left;
  cancelled ~then_:(fun { settle; _ } -> Eio.Promise.resolve settle (Ok ()));
  check (pair bool int) "a slot that crossed the cancel goes back" (false, 2) (!ran, !given_back)
;;

let () =
  run "slot scheduler held elsewhere"
    [ ( "slots"
      , [ test_case "nothing is granted until every holder is known" `Quick test_grants_held_back
        ; test_case "it is said before the first scheduler" `Quick test_too_late
        ; test_case "a borrowed slot" `Quick test_borrowed
        ] )
    ]
;;
