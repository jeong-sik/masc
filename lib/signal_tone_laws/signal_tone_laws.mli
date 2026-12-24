
val app : 'a1 list -> 'a1 list -> 'a1 list

module Nat :
 sig
  val ltb : int -> int -> bool
 end

val forallb : ('a1 -> bool) -> 'a1 list -> bool

val found : int -> int list -> int -> int list -> (int * int) option

val stands_out : int -> int list -> (int * int) option

type tone =
| Key of int * int
| Wanted
| Loud

val key_in : int -> int -> int list -> int list -> int -> tone option

val hear :
  int -> int -> int -> int list -> int list -> int option -> int option ->
  int -> tone option

val tell : int -> int option -> int -> bool * int option
