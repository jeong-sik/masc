
val fst : ('a1 * 'a2) -> 'a1



val add : int -> int -> int

val mul : int -> int -> int



module Nat :
 sig
  val max : int -> int -> int

  val min : int -> int -> int

  val divmod : int -> int -> int -> int -> int * int

  val div : int -> int -> int
 end

val existsb : ('a1 -> bool) -> 'a1 list -> bool

type schedule = { minutes : int list; hours : int list;
                  days_of_month : int list; months : int list;
                  days_of_week : int list; every_day_of_month : bool;
                  every_day_of_week : bool }

type clock = { minute : int; hour : int; day_of_month : int; month : 
               int; day_of_week : int }

val holds : int list -> int -> bool

val matches : schedule -> clock -> bool

val cron_step : int option -> int -> bool -> bool * int option

val interval_due : int -> int -> bool

val next_due : int -> int -> int -> int

val wait_for : int -> int -> int option -> int -> int
