
module Nat :
 sig
 end

type atom = { opens : int; bytes : int }

val step : int -> int

val line_at_or_below : int -> int -> int

val line_after : int -> int -> int

val line_at_or_after : int -> int -> int

val weigh : atom list -> (int * int) list * int

val on_grid : int -> int -> int -> int -> (int * int) list -> int option

val anywhere : int -> int -> (int * int) list -> int

val cut : int -> int -> int -> atom list -> int

val reach_back : int list -> int -> int
