
val negb : bool -> bool



module Nat :
 sig
 end

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

type supply =
| Blocked
| Fresh
| Resting

val supply_of : int -> int -> bool -> bool -> bool -> supply

val room_for_words : int -> int -> int -> bool

type source =
| Listed of string
| Draw
| Revisit

val choose : string list -> (string -> bool) -> bool -> source

type hearing = { upload : string; heard : int }

val since : int -> hearing option -> int

val oldest : int -> hearing list -> hearing option

val still_free : supply -> int option -> int option -> bool

val promised : bool -> bool -> int -> int option -> bool
