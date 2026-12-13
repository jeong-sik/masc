
val enabled :
  ('a1 -> 'a2 -> bool) -> ('a1 -> 'a1 list list) -> 'a2 -> 'a1 -> bool

val replay :
  ('a1 -> 'a2 -> bool) -> ('a1 -> 'a2 -> 'a2) -> ('a1 -> 'a1 list list) ->
  'a2 -> 'a1 list -> 'a2 option

val certify :
  ('a1 -> 'a2 -> bool) -> ('a1 -> 'a2 -> 'a2) -> ('a1 -> 'a1 list list) ->
  'a2 -> 'a1 list -> 'a1 list -> bool

module Notification :
 sig
  type update =
  | Spent
  | Wait of int
  | Fire

  val receive : int -> update
 end
