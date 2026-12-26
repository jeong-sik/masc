
val negb : bool -> bool



module Nat :
 sig
 end

type kind =
| Bumper
| Promo
| Ad
| Campaign
| Original

type role =
| Notice
| Booked
| Introduced

val purpose : kind -> role

val accepts : kind -> bool -> bool -> bool -> bool -> bool

val evergreen : kind -> bool -> bool -> bool

val permitted : bool -> bool -> bool -> bool

val covers : bool -> bool -> bool -> bool -> bool

val within : int -> int -> int -> bool

val due : int -> int -> int -> bool -> bool -> bool

val unserved : int option -> int -> bool

val playable : int option -> int -> bool -> bool -> bool
