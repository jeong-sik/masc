
val negb : bool -> bool

val app : 'a1 list -> 'a1 list -> 'a1 list

type comparison =
| Eq
| Lt
| Gt

module Nat :
 sig
 end

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

type ('key, 'value) look = ('key * 'value) list

type ('key, 'value) news =
| Appeared of 'key * 'value
| Gone of 'key * 'value
| Changed of 'key * 'value * 'value

val changes :
  ('a1 -> 'a1 -> comparison) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) look ->
  ('a1, 'a2) look -> ('a1, 'a2) news list

val to_tell :
  ('a1 -> 'a1 -> comparison) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) look
  option -> ('a1, 'a2) look option -> ('a1, 'a2) news list

val named : ('a1, 'a2) news -> 'a1

val before : ('a1 -> 'a1 -> comparison) -> 'a1 option -> 'a1 -> bool

val in_turn :
  ('a1 -> 'a1 -> comparison) -> 'a1 option -> ('a1, 'a2) news list -> ('a1,
  'a2) news list

val settled :
  ('a1 -> 'a1 -> comparison) -> ('a1 -> bool) -> ('a1, 'a2) look -> ('a1,
  'a2) look -> ('a1, 'a2) look

val settle :
  ('a1 -> 'a1 -> comparison) -> ('a1 -> bool) -> ('a1, 'a2) look option ->
  ('a1, 'a2) look option -> ('a1, 'a2) look option

type battery = { plugged_in : bool; charge : int option }

val battery_step : int -> int -> bool option -> battery -> bool * bool option

val battery_told : bool -> int -> int -> bool option -> battery -> bool option
