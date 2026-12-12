
module Nat :
 sig
 end

type 'a slot =
| Unfilled
| Filled of 'a

val settle_slot : 'a1 slot -> ('a1 -> 'a1 option) -> 'a1 slot

val display_next : int -> int -> int

val cache_allowed : bool -> bool -> bool
