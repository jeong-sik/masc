
val negb : bool -> bool

type comparison =
| Eq
| Lt
| Gt

module Nat :
 sig
 end

type ('key, 'value) look = ('key * 'value) list

type ('key, 'value) news =
| Appeared of 'key * 'value
| Gone of 'key * 'value
| Changed of 'key * 'value * 'value

val changes :
  ('a1 -> 'a1 -> comparison) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) look ->
  ('a1, 'a2) look -> ('a1, 'a2) news list

val watch :
  ('a1 -> 'a1 -> comparison) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) look
  option -> ('a1, 'a2) look option -> ('a1, 'a2) look option * ('a1, 'a2)
  news list

type battery = { plugged_in : bool; charge : int option }

val battery_step : int -> int -> bool option -> battery -> bool * bool option
