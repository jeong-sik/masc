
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

module Invocation :
 sig
  val current_trace : 'a1 option option -> (unit -> 'a1 option) -> 'a1 option

  val event_id : 'a1 option -> (unit -> 'a1) -> 'a1

  type entry =
  | Full
  | Single

  type 'e outcome =
  | Answer
  | Terminal_tool
  | Yielded
  | Returned_error of 'e
  | Raised of 'e

  type 'e action =
  | Finish
  | Continue
  | Fail of 'e

  val settle : entry -> 'a1 outcome -> 'a1 action * bool option
 end
