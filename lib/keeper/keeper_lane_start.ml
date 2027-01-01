type reason =
  | Individual_start
  | Server_start

type ticks =
  { first : Monotonic_deadline.t
  ; waiting_until : Monotonic_deadline.t option Atomic.t
  }

type t =
  | At_launch
  | At_next_tick of ticks

let at_next_tick ~now ~tick_after =
  let first = tick_after now in
  let second = tick_after first in
  let at tick = Monotonic_deadline.after ~seconds:(tick -. now) in
  At_next_tick { first = at first; waiting_until = Atomic.make (Some (at second)) }
;;

let until_first_tick ticks = Monotonic_deadline.remaining_seconds ticks.first

let waiting_for_addons = function
  | At_launch -> false
  | At_next_tick ticks -> Option.is_some (Atomic.get ticks.waiting_until)
;;

type readiness =
  | Open
  | Wait of float
  | Expired

let check start ~still_starting =
  match start with
  | At_launch -> Open
  | At_next_tick { waiting_until; _ } ->
    (match Atomic.get waiting_until with
     | None -> Open
     | Some until as waiting ->
       (* Looking up the workers may yield to the other turn path. Neither
          path can put back a wait the other has ended. *)
       if not (still_starting ())
       then (
         Atomic.set waiting_until None;
         Open)
       else
         let remaining = Monotonic_deadline.remaining_seconds until in
         if remaining > 0.
         then if Option.is_some (Atomic.get waiting_until) then Wait remaining else Open
         else if Atomic.compare_and_set waiting_until waiting None
         then Expired
         else Open)
;;
