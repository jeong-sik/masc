
module Nat :
 sig
 end

val number : int -> int -> int

val current : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> bool

type 'a change =
| Keep
| Start of 'a
| Cancel
| Replace of 'a

val follow : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> 'a1 change
