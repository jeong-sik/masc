
val add : int -> int -> int



module Nat :
 sig
 end

type budget = { left_over : int; counted : int }

val admit : int -> int -> int -> budget -> bool * budget

val retry : int -> int -> int -> bool -> int -> int * int
