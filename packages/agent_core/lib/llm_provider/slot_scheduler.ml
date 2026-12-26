(** Slot scheduler for LLM requests.

    [Seat_order_laws] decides who gets a slot. It is extracted from
    [proofs/seat_order], where its order and its counts are proved for any
    number of callers. This module keeps that state under a [Stdlib.Mutex],
    settles a grant against a departure with a compare-and-set, and wakes
    each waiter through its own [Eio.Promise] after the mutex is released.
    A critical section only moves the state and never blocks or switches
    fibers, so it also runs outside an Eio fiber ({!reconfigure} from a
    config load).

    @since 0.96.0 *)

type waiter_state =
  | Waiting
  | Granted
  | Cancelled

type waiter =
  { resolver : unit Eio.Promise.u
  ; state : waiter_state Atomic.t
  ; admission_class : Admission_class.t
  }

(* While grants are held back the laws run on an allowance of 0: nobody is
   granted a slot, waiters line up in their order, and a slot that comes back
   is handed to nobody. [max_slots] and [priority_run_limit] keep what the
   scheduler was given. *)
type own =
  { mutable seats : waiter Seat_order_laws.seats
  ; mutable max_slots : int
  ; mutable priority_run_limit : int option
  ; mutable held_back : bool
  ; mutex : Stdlib.Mutex.t
  }

type answer =
  | Lent
  | Queued
  | Refused of exn

type loan =
  { answer : answer Eio.Promise.t
  ; settled : (unit, exn) result Eio.Promise.t
  ; leave : unit -> [ `Left_queue | `Owns_slot ]
  }

type lender =
  { ask : Admission_class.t -> loan
  ; ask_free : unit -> bool
  ; give_back : unit -> unit
  }

type t =
  | Own of own
  | Borrowed of lender

exception Slots_held_elsewhere

(* Where the slots of this process are counted. *)
type counting =
  | Not_started
  | Granting
  | Holding_back of own list
  | Elsewhere

let counting = ref Not_started
let counting_mutex = Stdlib.Mutex.create ()

let hold_elsewhere () =
  Stdlib.Mutex.protect counting_mutex (fun () ->
    match !counting with
    | Not_started | Elsewhere -> counting := Elsewhere
    | Granting | Holding_back _ ->
      invalid_arg "Slot_scheduler.hold_elsewhere: this process already counts slots")
;;

let borrowed lender = Borrowed lender

let check_allowance ~caller ~max_slots ~priority_run_limit =
  if max_slots < 1
  then
    invalid_arg
      (Printf.sprintf "Slot_scheduler.%s: max_slots must be >= 1, got %d" caller max_slots);
  match priority_run_limit with
  | Some limit when limit < 1 ->
    invalid_arg
      (Printf.sprintf
         "Slot_scheduler.%s: priority_run_limit must be >= 1, got %d"
         caller
         limit)
  | Some _ | None -> ()
;;

let create ~max_slots ~priority_run_limit =
  check_allowance ~caller:"create" ~max_slots ~priority_run_limit;
  let scheduler ~held_back =
    { seats =
        Seat_order_laws.open_seats (if held_back then 0 else max_slots) priority_run_limit
    ; max_slots
    ; priority_run_limit
    ; held_back
    ; mutex = Stdlib.Mutex.create ()
    }
  in
  Stdlib.Mutex.protect counting_mutex (fun () ->
    match !counting with
    | Elsewhere -> raise Slots_held_elsewhere
    | Not_started | Granting ->
      counting := Granting;
      Own (scheduler ~held_back:false)
    | Holding_back others ->
      let own = scheduler ~held_back:true in
      counting := Holding_back (own :: others);
      Own own)
;;

(* Takes a free slot, or joins the line of its class. *)
let request_slot t ~admission_class =
  Stdlib.Mutex.protect t.mutex (fun () ->
    if Seat_order_laws.seat_is_free t.seats
    then (
      t.seats <- Seat_order_laws.take_free_seat t.seats;
      `Got_slot)
    else (
      let promise, resolver = Eio.Promise.create () in
      let waiter = { resolver; state = Atomic.make Waiting; admission_class } in
      t.seats <- Seat_order_laws.join admission_class waiter t.seats;
      `Wait (promise, waiter)))
;;

(* A waiter that gave up refuses the slot. It can still be in line: it
   leaves under the mutex only after it moved its state. *)
let claim waiter = Atomic.compare_and_set waiter.state Waiting Granted

let wake waiter = Eio.Promise.resolve waiter.resolver ()

let release_slot = function
  | Borrowed lender -> lender.give_back ()
  | Own t ->
    let next =
      Stdlib.Mutex.protect t.mutex (fun () ->
        if t.seats.Seat_order_laws.held <= 0
        then invalid_arg "Slot_scheduler.release_slot: active count underflow";
        let next, seats = Seat_order_laws.give_back claim t.seats in
        t.seats <- seats;
        next)
    in
    Option.iter wake next
;;

(* Under [t.mutex]. Returns the waiters to wake once it is released. *)
let apply_allowance t =
  let allowed = if t.held_back then 0 else t.max_slots in
  let granted, seats =
    Seat_order_laws.set_allowance claim allowed t.priority_run_limit t.seats
  in
  t.seats <- seats;
  granted
;;

let reconfigure t ~max_slots ~priority_run_limit =
  check_allowance ~caller:"reconfigure" ~max_slots ~priority_run_limit;
  match t with
  | Borrowed _ -> raise Slots_held_elsewhere
  | Own t ->
    let granted =
      Stdlib.Mutex.protect t.mutex (fun () ->
        t.max_slots <- max_slots;
        t.priority_run_limit <- priority_run_limit;
        apply_allowance t)
    in
    List.iter wake granted
;;

let hold_back_grants () =
  Stdlib.Mutex.protect counting_mutex (fun () ->
    match !counting with
    | Not_started -> counting := Holding_back []
    | Granting | Holding_back _ | Elsewhere ->
      invalid_arg "Slot_scheduler.hold_back_grants: this process already counts slots");
  fun () ->
    let schedulers =
      Stdlib.Mutex.protect counting_mutex (fun () ->
        match !counting with
        | Holding_back schedulers ->
          counting := Granting;
          schedulers
        | Not_started | Granting | Elsewhere -> [])
    in
    List.iter
      (fun t ->
         Stdlib.Mutex.protect t.mutex (fun () ->
           t.held_back <- false;
           apply_allowance t)
         |> List.iter wake)
      schedulers
;;

let count_held = function
  | Borrowed _ -> raise Slots_held_elsewhere
  | Own t ->
    Stdlib.Mutex.protect t.mutex (fun () -> t.seats <- Seat_order_laws.take_free_seat t.seats)
;;

(* Whether a waiter whose wait has ended owns a slot is decided by its state
   transition, never by which fiber finished first. [release_slot] hands a
   slot over with the CAS Waiting -> Granted; a waiter that wins the CAS
   Waiting -> Cancelled here was never handed one and leaves the queue. A
   waiter that loses it was granted the slot in the same instant, however
   its wait ended, and owns it: it is used or returned, never dropped.
   ([Fiber.first] discards the later of two results, so a wait raced
   against a timer can end "expired" with the grant already made.) *)
let leave_or_own t waiter =
  if Atomic.compare_and_set waiter.state Waiting Cancelled
  then (
    Stdlib.Mutex.protect t.mutex (fun () ->
      t.seats
      <- Seat_order_laws.leave (fun other -> other == waiter) waiter.admission_class t.seats);
    `Left_queue)
  else (
    match Atomic.get waiter.state with
    | Granted -> `Owns_slot
    | Cancelled -> invalid_arg "Slot_scheduler: waiter cancelled more than once"
    | Waiting -> invalid_arg "Slot_scheduler: invalid waiter state transition")
;;

type wait_end =
  | Wait_granted
  | Wait_expired

(* One request that has no slot yet: how to wait for it and how to give up.
   [wait] runs [on_queue] once the request is known to be in line. *)
type ticket =
  { wait : on_queue:(unit -> unit) -> unit
  ; leave : unit -> [ `Left_queue | `Owns_slot ]
  }

let request t ~admission_class =
  match t with
  | Own own ->
    (match request_slot own ~admission_class with
     | `Got_slot -> `Got_slot
     | `Wait (promise, waiter) ->
       `Wait
         { wait =
             (fun ~on_queue ->
               on_queue ();
               Eio.Promise.await promise)
         ; leave = (fun () -> leave_or_own own waiter)
         })
  | Borrowed lender ->
    let loan = lender.ask admission_class in
    `Wait
      { wait =
          (fun ~on_queue ->
            match Eio.Promise.await loan.answer with
            | Lent -> ()
            | Refused exn -> raise exn
            | Queued ->
              on_queue ();
              (match Eio.Promise.await loan.settled with
               | Ok () -> ()
               | Error exn -> raise exn))
      ; leave = loan.leave
      }
;;

(* [on_queue] runs inside the arm that leaves the queue on any exception, so
   a raising observer cannot strand the waiter. The finisher it returns is
   handed back for [with_permit] to run under the slot's release. *)
let acquire ?on_queue t ~admission_class =
  match request t ~admission_class with
  | `Got_slot -> None
  | `Wait ticket ->
    let finish = ref None in
    (try
       ticket.wait ~on_queue:(fun () ->
         finish := Option.map (fun on_queue -> on_queue ()) on_queue);
       !finish
     with
     | exn ->
       (match ticket.leave () with
        | `Left_queue -> ()
        | `Owns_slot ->
          (* The slot was transferred to this waiter before the exception.
             Return it to the next waiter. *)
          release_slot t);
       raise exn)
;;

type permit_wait =
  | Before_any_wait
  | Waiting_for_permit
  | Wait_settled_at of float

(* [acquire] whose wait for a slot ends at [deadline_at] on [clock]; a
   deadline already passed asks for no slot. A wait that happens is written
   to the caller's [wait] cell as it begins and as it ends, however it ends,
   with the instant it ended on [clock]; a slot granted at once is no wait
   and writes nothing; one that has to be borrowed is always waited for. An
   [Atomic.set] neither raises nor blocks, so the
   caller's cell cannot cost the wait its slot or its place in the queue. *)
let acquire_until ?wait ?on_queue ~clock ~deadline_at ~admission_class t =
  let remaining = deadline_at -. Eio.Time.now clock in
  if Float.compare remaining 0.0 <= 0
  then Error `Permit_wait_expired
  else (
    match request t ~admission_class with
    | `Got_slot -> Ok None
    | `Wait ticket ->
      let note state = Option.iter (fun cell -> Atomic.set cell state) wait in
      note Waiting_for_permit;
      (* Set inside the bounded wait, so a raising [on_queue] reaches the arm
         that leaves the queue; an expiry still finds the finisher here. *)
      let finish = ref None in
      Fun.protect
        ~finally:(fun () -> note (Wait_settled_at (Eio.Time.now clock)))
        (fun () ->
           match
             Eio.Time.with_timeout clock remaining (fun () ->
               Ok
                 (ticket.wait ~on_queue:(fun () ->
                    finish := Option.map (fun on_queue -> on_queue ()) on_queue)))
           with
           | Ok () -> Ok !finish
           | Error `Timeout ->
             (match ticket.leave () with
              | `Left_queue ->
                Option.iter (fun finish -> finish Wait_expired) !finish;
                Error `Permit_wait_expired
              | `Owns_slot ->
                (* Granted as the deadline passed: the wait this deadline bounded
                   is over and the slot is this caller's. *)
                Ok !finish)
           | exception exn ->
             (match ticket.leave () with
              | `Left_queue -> ()
              | `Owns_slot -> release_slot t);
             raise exn))
;;

(* The slot goes back whether [f] returned, raised or was cancelled:
   [release_slot] takes only the scheduler's [Stdlib.Mutex] and performs no
   effect, so a fiber whose cancellation is already requested still returns
   the slot in full. *)
let release_after t f = Fun.protect f ~finally:(fun () -> release_slot t)

(* A granted wait's finisher runs under the release, so one that raises
   still gives the slot back. *)
let run_granted finish f () =
  Option.iter (fun finish -> finish Wait_granted) finish;
  f ()
;;

let with_permit ?on_queue ~admission_class t f =
  let finish = acquire ?on_queue t ~admission_class in
  release_after t (run_granted finish f)
;;

let with_permit_until ?wait ?on_queue ~clock ~deadline_at ~admission_class t f =
  match acquire_until ?wait ?on_queue ~clock ~deadline_at ~admission_class t with
  | Error `Permit_wait_expired as expired -> expired
  | Ok finish -> Ok (release_after t (run_granted finish f))
;;

(* A slot is free here on the terms [request_slot] takes one at once, so a
   request taken here never passes a waiter. Nothing is queued when there is
   none. *)
let try_acquire = function
  | Borrowed lender -> lender.ask_free ()
  | Own t ->
    Stdlib.Mutex.protect t.mutex (fun () ->
      let free = Seat_order_laws.seat_is_free t.seats in
      if free then t.seats <- Seat_order_laws.take_free_seat t.seats;
      free)
;;

(* The wait's finisher runs as the slot is granted. A raise from it hands the
   slot back, so the caller holds a slot only when this returns. *)
let acquire_held ?on_queue ~admission_class t =
  let finish = acquire ?on_queue t ~admission_class in
  match Option.iter (fun finish -> finish Wait_granted) finish with
  | () -> ()
  | exception exn ->
    release_slot t;
    raise exn
;;

let release = release_slot

(* ── Capacity Query ───────────────────────────── *)

type snapshot =
  { max_slots : int
  ; active : int
  ; available : int
  ; queue_length : int
  }

let snapshot_here = function
  | Borrowed _ -> None
  | Own t ->
    let seats, max_slots =
      Stdlib.Mutex.protect t.mutex (fun () -> t.seats, t.max_slots)
    in
    Some
      { max_slots
      ; active = seats.Seat_order_laws.held
      ; available = Int.max 0 (seats.allowance - seats.held)
      ; queue_length = Seat_order_laws.waiting_count seats
      }
;;

let snapshot t =
  match snapshot_here t with
  | Some snapshot -> snapshot
  | None -> raise Slots_held_elsewhere
;;
