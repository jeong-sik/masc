
val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

type status =
| Accepted
| Ready
| Running
| Completed
| Failed

type decision =
| Move
| Refresh
| Invalid
| Closed

val decide : status -> status -> decision

val terminal : status -> bool

val successors : status -> status list

module Snapshot :
 sig
  val prefer : 'a1 option -> 'a1 option -> 'a1 option

  val owner : 'a1 -> 'a1 option -> 'a1 option -> 'a1 option
 end

module Recovery :
 sig
  val route :
    ('a1 -> 'a1 -> bool) -> ('a1 -> bool) -> 'a1 -> 'a1 -> 'a1 option -> 'a1
    list option
 end
