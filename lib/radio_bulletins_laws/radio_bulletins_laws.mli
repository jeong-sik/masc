
val negb : bool -> bool



module Nat :
 sig
 end

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

val fits : int -> int -> int -> int -> int option -> bool

val asks_until : int -> int -> int -> int

val asks : int -> int option -> bool

type 'f edition = { ed_hour : int; ed_file : 'f; ed_places : int list }

val known : int list -> int -> bool

val adds : int list -> int list -> bool

val takes_over :
  ('a1 -> 'a1 -> bool) -> 'a1 edition option -> 'a1 edition -> bool

val lives : ('a1 -> 'a1 -> bool) -> int -> 'a1 edition -> 'a1 edition -> bool

val served :
  ('a1 -> 'a1 -> bool) -> int -> 'a1 edition list -> 'a1 edition -> 'a1
  edition list

val shares : int -> int -> bool -> int -> int -> bool

val doubled : int -> int

val pause : int -> int -> int -> int
