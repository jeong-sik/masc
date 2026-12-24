
val negb : bool -> bool

val fst : ('a1 * 'a2) -> 'a1

val snd : ('a1 * 'a2) -> 'a2

val length : 'a1 list -> int

val app : 'a1 list -> 'a1 list -> 'a1 list

module Nat :
 sig
 end

val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list

val firstn : int -> 'a1 list -> 'a1 list

val hd : 'a1 -> 'a1 list -> 'a1

val rev : 'a1 list -> 'a1 list

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

type knock = int * int

type 'peer held = ('peer * knock list) list

val knocks_of : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 held -> knock list

val others : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 held -> 'a1 held

val same_ports : int list -> int list -> bool

val recent : int -> int -> knock list -> knock list

val begun : int -> knock list -> knock list

val knocked :
  ('a1 -> 'a1 -> bool) -> int list -> int -> int -> 'a1 held -> 'a1 -> int ->
  int -> bool * 'a1 held
