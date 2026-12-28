
val negb : bool -> bool



module Nat :
 sig
 end

val forallb : ('a1 -> bool) -> 'a1 list -> bool

val agreed : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 option

val recording :
  ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> ('a1 * 'a1 option) option

val single : 'a1 list -> 'a1 option

type page =
| Continue
| Publish
| Omit

val releases : bool -> int -> int -> int -> int -> page

val studio : bool -> bool -> bool -> bool
