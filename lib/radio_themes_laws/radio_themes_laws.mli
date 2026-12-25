
val app : 'a1 list -> 'a1 list -> 'a1 list

module Nat :
 sig
  val divmod : int -> int -> int -> int -> int * int
 end

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

type way_out =
| From_point of int
| On_beat of int
| Anywhere

val next_beat : int -> int -> int

val leaves : way_out -> int -> int -> int

type 'slot use =
| Opens of 'slot
| Signs
| Fills

val announces : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 use -> bool

val following : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> 'a1 list

val next_in_turn :
  ('a1 -> 'a1 -> bool) -> ('a1 -> bool) -> 'a1 option -> 'a1 list -> 'a1
  option
