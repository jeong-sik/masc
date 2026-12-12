
val negb : bool -> bool



module Nat :
 sig
 end

val skipn : int -> 'a1 list -> 'a1 list

type 'a slot =
| Unfilled
| Filled of 'a

val settle_slot : 'a1 slot -> ('a1 -> 'a1 option) -> 'a1 slot

val display_next : int -> int -> int

val cache_allowed : bool -> bool -> bool

val window : int -> 'a1 list -> 'a1 list

val window_step : int -> 'a1 list -> 'a1 -> 'a1 list

val selected_step : 'a1 option -> 'a1 option option -> 'a1 option option

val decision_visible : int -> int -> int -> bool

val one_line : bool -> bool -> bool

val segment_after : int -> int -> int option

val may_follow : bool -> bool -> bool -> bool
