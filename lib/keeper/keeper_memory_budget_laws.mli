
module Nat :
 sig
 end

val twice : int -> int -> int

val hard_limit : int -> int -> int

type 'reason verdict =
| Quiet
| Wake
| Refuse of int * 'reason

val growing : int -> int -> int -> bool

val classify : int -> int -> int -> int -> (unit -> 'a1 option) -> 'a1 verdict
