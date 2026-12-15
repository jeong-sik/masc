
val negb : bool -> bool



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
