
val negb : bool -> bool



module Nat :
 sig
 end

type witness = (bool * int) option

val replacement : bool -> int -> witness -> int -> bool

val named_below : bool -> int -> witness -> int -> int

val split_at : bool -> int -> int -> int -> int
