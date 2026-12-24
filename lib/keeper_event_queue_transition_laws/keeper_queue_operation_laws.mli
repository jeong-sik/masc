
val negb : bool -> bool



val hd_error : 'a1 list -> 'a1 option

val existsb : ('a1 -> bool) -> 'a1 list -> bool



type issuer =
| Operator
| Scheduled
| Turn

type action =
| Cancel
| Transfer
| Acknowledge
| Complete

val accepts : issuer -> action -> bool -> bool

val keep : issuer -> bool

val available : issuer -> bool -> bool

val retired : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool

module PausedAck :
 sig
  type ('r, 'e) delivery =
  | Fresh of 'r
  | Replayed of 'r
  | Incomplete of 'e

  val reconcile :
    ('a1 -> bool) -> ('a1 -> bool) -> 'a2 -> (unit -> ('a1, 'a2) delivery) ->
    ('a1 -> 'a2 option) -> 'a1 option -> ('a1, 'a2) delivery
 end

module Snapshot :
 sig
  val same_clocks : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool

  val retained :
    ('a1 -> 'a1 -> bool) -> ('a1 -> 'a2 list) -> ('a2 -> 'a2 -> bool) -> 'a1
    -> 'a1 -> bool

  val exact :
    ('a1 -> 'a1 -> bool) -> ('a1 -> 'a2 list) -> ('a2 -> 'a2 -> bool) -> ('a1
    -> bool) -> 'a1 -> 'a1 -> bool
 end

module Fifo :
 sig
  type 'a t = { front : 'a list; back_rev : 'a list; size : int }

  val front : 'a1 t -> 'a1 list

  val back_rev : 'a1 t -> 'a1 list

  val size : 'a1 t -> int

  val of_list : 'a1 list -> 'a1 t

  val view : 'a1 t -> 'a1 list

  val normalize : 'a1 list -> 'a1 list -> int -> 'a1 t

  val enqueue : 'a1 t -> 'a1 -> 'a1 t

  val peek : 'a1 t -> 'a1 option

  val find_back : ('a1 -> bool) -> 'a1 list -> 'a1 option -> 'a1 option

  val find_first : ('a1 -> bool) -> 'a1 t -> 'a1 option

  val dequeue : 'a1 t -> ('a1 * 'a1 t) option
 end
