(** Slot scheduler for LLM requests.

    [Seat_order_laws] decides which class gets a slot. It is extracted
    from [proofs/seat_order]. This module assigns a Background turn to
    a producer and settles grants and departures under the same mutex
    as the class decision. It wakes
    each waiter through its own [Eio.Promise] after the mutex is released.
    A critical section only moves the state and never blocks or switches
    fibers, so it also runs outside an Eio fiber ({!reconfigure} from a
    config load).

    @since 0.96.0 *)

type waiter_state =
  | Waiting
  | Granted
  | Cancelled

type background_flow = unit ref

let create_background_flow () = ref ()
let shared_flow = create_background_flow ()

type waiter =
  { resolver : unit Eio.Promise.u
  ; mutable state : waiter_state
  ; admission_class : Admission_class.t
  ; flow : background_flow
  }

(* The class scheduler sees one ticket per request, including on a
   batch grant at reconfiguration. Background tickets are interchangeable:
   each names the next turn of a nonempty producer, never a particular
   waiter. Keep the ring in turn order and one FIFO per active producer. *)
type ticket = Foreground of waiter | Background_turn

module Background = struct
  module Line = Seat_order_laws
  type t = (background_flow * waiter Line.line) list

  let rec join waiter = function
    | [] -> [ waiter.flow, Line.join_line waiter Line.empty_line ]
    | (flow, line) :: rest when flow == waiter.flow ->
      (flow, Line.join_line waiter line) :: rest
    | group :: rest -> group :: join waiter rest
  ;;

  let take = function
    | [] -> invalid_arg "Slot_scheduler: no producer for background turn"
    | (flow, line) :: rest ->
      (match Line.take_oldest (fun _ -> true) line with
       | None, _ -> invalid_arg "Slot_scheduler: empty background flow"
       | Some waiter, tail ->
         waiter, if Line.line_is_empty tail then rest else rest @ [ flow, tail ])
  ;;

  let rec leave waiter = function
    | [] -> invalid_arg "Slot_scheduler: absent background flow"
    | (flow, line) :: rest when flow == waiter.flow ->
      (match Line.without_first (fun w -> w == waiter) (Line.waiting_in line) with
       | [] -> rest
       | ln_front -> (flow, { Line.ln_front; ln_back = [] }) :: rest)
    | group :: rest -> group :: leave waiter rest
  ;;
end

type t =
  { mutable seats : ticket Seat_order_laws.seats
  ; mutable background : Background.t
  ; mutex : Stdlib.Mutex.t
  }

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
  { seats = Seat_order_laws.open_seats max_slots priority_run_limit
  ; background = []
  ; mutex = Stdlib.Mutex.create ()
  }
;;

(* Takes a free slot, or joins the line of its class. *)
let request_slot ?(background_flow = shared_flow) t ~admission_class =
  Stdlib.Mutex.protect t.mutex (fun () ->
    if Seat_order_laws.seat_is_free t.seats
    then (
      t.seats <- Seat_order_laws.take_free_seat t.seats;
      `Got_slot)
    else (
      let promise, resolver = Eio.Promise.create () in
      let waiter = { resolver; state = Waiting; admission_class; flow = background_flow } in
      let ticket =
        match admission_class with
        | Priority | Standard -> Foreground waiter
        | Background ->
          t.background <- Background.join waiter t.background;
          Background_turn
      in
      t.seats <- Seat_order_laws.join admission_class ticket t.seats;
      `Wait (promise, waiter)))
;;

(* Every queued ticket is live. Cancellation removes the ticket and
   the waiter together under this same lock. *)
let grant t ticket =
  let waiter = match ticket with
    | Foreground waiter -> waiter
    | Background_turn ->
      let waiter, remaining = Background.take t.background in
      t.background <- remaining;
      waiter
  in
  waiter.state <- Granted;
  waiter
;;

let wake waiter = Eio.Promise.resolve waiter.resolver ()

let release_slot t =
  let next =
    Stdlib.Mutex.protect t.mutex (fun () ->
      if t.seats.Seat_order_laws.held <= 0
      then invalid_arg "Slot_scheduler.release_slot: active count underflow";
      let next, seats = Seat_order_laws.give_back (fun _ -> true) t.seats in
      t.seats <- seats;
      Option.map (grant t) next)
  in
  Option.iter wake next
;;

let reconfigure t ~max_slots ~priority_run_limit =
  check_allowance ~caller:"reconfigure" ~max_slots ~priority_run_limit;
  let granted =
    Stdlib.Mutex.protect t.mutex (fun () ->
      let granted, seats =
        Seat_order_laws.set_allowance (fun _ -> true) max_slots priority_run_limit t.seats
      in
      t.seats <- seats;
      List.map (grant t) granted)
  in
  List.iter wake granted
;;

(* Whether a waiter whose wait has ended owns a slot is decided by its state
   transition, never by which fiber finished first. If cancellation takes
   the lock first, the waiter leaves without a grant. Otherwise the waiter
   was granted the slot in the same instant, however
   its wait ended, and owns it: it is used or returned, never dropped.
   ([Fiber.first] discards the later of two results, so a wait raced
   against a timer can end "expired" with the grant already made.) *)
let leave_or_own t waiter =
  Stdlib.Mutex.protect t.mutex (fun () ->
    match waiter.state with
    | Granted -> `Owns_slot
    | Cancelled -> invalid_arg "Slot_scheduler: waiter cancelled more than once"
    | Waiting ->
      (match waiter.admission_class with
       | Background -> t.background <- Background.leave waiter t.background
       | Priority | Standard -> ());
      let gone = function Foreground w -> w == waiter | Background_turn -> true in
      t.seats <- Seat_order_laws.leave gone waiter.admission_class t.seats;
      waiter.state <- Cancelled;
      `Left_queue)
;;

type wait_end =
  | Wait_granted
  | Wait_expired

(* [on_queue] runs inside the arm that leaves the queue on any exception, so
   a raising observer cannot strand the waiter. The finisher it returns is
   handed back for [with_permit] to run under the slot's release. *)
let acquire ?on_queue ?background_flow t ~admission_class =
  match request_slot ?background_flow t ~admission_class with
  | `Got_slot -> None
  | `Wait (promise, waiter) ->
    (try
       let finish = Option.map (fun on_queue -> on_queue ()) on_queue in
       Eio.Promise.await promise;
       finish
     with
     | exn ->
       (match leave_or_own t waiter with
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
   and writes nothing. An [Atomic.set] neither raises nor blocks, so the
   caller's cell cannot cost the wait its slot or its place in the queue. *)
let acquire_until ?wait ?on_queue ~clock ~deadline_at ~admission_class t =
  let remaining = deadline_at -. Eio.Time.now clock in
  if Float.compare remaining 0.0 <= 0
  then Error `Permit_wait_expired
  else (
    match request_slot t ~admission_class with
    | `Got_slot -> Ok None
    | `Wait (promise, waiter) ->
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
               finish := Option.map (fun on_queue -> on_queue ()) on_queue;
               Ok (Eio.Promise.await promise))
           with
           | Ok () -> Ok !finish
           | Error `Timeout ->
             (match leave_or_own t waiter with
              | `Left_queue ->
                Option.iter (fun finish -> finish Wait_expired) !finish;
                Error `Permit_wait_expired
              | `Owns_slot ->
                (* Granted as the deadline passed: the wait this deadline bounded
                   is over and the slot is this caller's. *)
                Ok !finish)
           | exception exn ->
             (match leave_or_own t waiter with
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
let try_acquire t =
  Stdlib.Mutex.protect t.mutex (fun () ->
    let free = Seat_order_laws.seat_is_free t.seats in
    if free then t.seats <- Seat_order_laws.take_free_seat t.seats;
    free)
;;

(* The wait's finisher runs as the slot is granted. A raise from it hands the
   slot back, so the caller holds a slot only when this returns. *)
let acquire_held ?on_queue ?background_flow ~admission_class t =
  let finish = acquire ?on_queue ?background_flow t ~admission_class in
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

let read_seats t = Stdlib.Mutex.protect t.mutex (fun () -> t.seats)

let capacity ({ Seat_order_laws.allowance; held; _ } as seats) =
  { max_slots = allowance
  ; active = held
  ; available = Int.max 0 (allowance - held)
  ; queue_length = Seat_order_laws.waiting_count seats
  }
;;

let snapshot t = capacity (read_seats t)

type wait_snapshot =
  { usage : snapshot
  ; queue_class : Admission_class.t
  ; same_class : int
  ; priority_run_limit : int option
  }

let wait_snapshot ~queue_class t =
  let seats = read_seats t in
  let line = Seat_order_laws.line_of queue_class seats in
  { usage = capacity seats
  ; queue_class
  ; same_class = List.length (Seat_order_laws.waiting_in line)
  ; priority_run_limit = seats.run_limit
  }
;;
