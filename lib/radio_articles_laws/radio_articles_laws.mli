
module Nat :
 sig
 end

val prefer : int -> int -> bool

type excerpt =
| Whole
| Sentence of int
| Ellipsis of int

val inside : int -> int -> bool

val quote : int -> int -> int -> int -> excerpt

val include_section : int -> int -> int option

val picture : bool -> bool -> bool -> bool
