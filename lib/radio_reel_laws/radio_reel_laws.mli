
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

val in_month : bool -> bool -> bool -> bool -> bool

val fits_day : bool -> bool -> bool -> bool -> bool

val inside_rest : int -> int -> int -> int -> bool

val stronger : int -> int -> int -> bool

val scheduled : bool -> bool -> bool -> bool

val current : bool -> bool -> bool -> bool

val page : bool -> bool -> bool -> bool

type supply = { has_notice : bool; has_music : bool }

val empty_supply : supply

val include_kind : supply -> kind -> supply

val ready : supply -> bool
