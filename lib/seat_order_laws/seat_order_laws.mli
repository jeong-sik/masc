
val negb : bool -> bool



val add : int -> int -> int

val sub : int -> int -> int

module Nat :
 sig
  val pred : int -> int

  val ltb : int -> int -> bool
 end

type seat_class =
| Priority
| Standard
| Background

val all_seat_classes : seat_class list

type 'w line = { ln_front : 'w list; ln_back : 'w list }

val empty_line : 'a1 line

val waiting_in : 'a1 line -> 'a1 list

val line_is_empty : 'a1 line -> bool

val join_line : 'a1 -> 'a1 line -> 'a1 line

val first_claimed : ('a1 -> bool) -> 'a1 list -> 'a1 option * 'a1 list

val take_oldest : ('a1 -> bool) -> 'a1 line -> 'a1 option * 'a1 line

val without_first : ('a1 -> bool) -> 'a1 list -> 'a1 list

type 'w seats = { priority_line : 'w line; standard_line : 'w line;
                  background_line : 'w line; priority_run : int;
                  foreground_run : int; held : int; allowance : int;
                  run_limit : int option }

val open_seats : int -> int option -> 'a1 seats

val line_of : seat_class -> 'a1 seats -> 'a1 line

val with_line : seat_class -> 'a1 line -> 'a1 seats -> 'a1 seats

val with_runs : int -> int -> 'a1 seats -> 'a1 seats

val with_held : int -> 'a1 seats -> 'a1 seats

val nobody_waits : 'a1 seats -> bool

val waiting_count : 'a1 seats -> int

val limit_reached : int option -> int -> bool

val next_class : 'a1 seats -> seat_class option

val passed_over : 'a1 seats -> 'a1 line -> int -> int

val count_grant : seat_class -> 'a1 seats -> 'a1 seats

val settle_runs : 'a1 seats -> 'a1 seats

val grant_within :
  ('a1 -> bool) -> 'a2 list -> 'a1 seats -> 'a1 option * 'a1 seats

val grant : ('a1 -> bool) -> 'a1 seats -> 'a1 option * 'a1 seats

val seat_is_free : 'a1 seats -> bool

val take_free_seat : 'a1 seats -> 'a1 seats

val join : seat_class -> 'a1 -> 'a1 seats -> 'a1 seats

val leave : ('a1 -> bool) -> seat_class -> 'a1 seats -> 'a1 seats

val give_back : ('a1 -> bool) -> 'a1 seats -> 'a1 option * 'a1 seats

val hand_out : ('a1 -> bool) -> int -> 'a1 seats -> 'a1 list * 'a1 seats

val set_allowance :
  ('a1 -> bool) -> int -> int option -> 'a1 seats -> 'a1 list * 'a1 seats
