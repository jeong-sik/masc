
val negb : bool -> bool



val eqb : bool -> bool -> bool

module Nat :
 sig
 end

val forallb : ('a1 -> bool) -> 'a1 list -> bool

type 'name origin = { secure : bool; host : 'name; port : int }

type reach =
| This_computer
| Inside
| Everyone

type 'name place = { origin_of : 'name origin; reached_by : reach }

type 'name request = { at_place : 'name place; carries : bool; hops : int }

type refusal =
| Too_many_hops
| Leaves_https
| Comes_nearer

type 'name step =
| Follow of 'name request
| Refuse of refusal

val same_origin : ('a1 -> 'a1 -> bool) -> 'a1 origin -> 'a1 origin -> bool

val nearer : reach -> reach -> bool

val arrive : 'a1 request -> reach -> 'a1 request

val follow : ('a1 -> 'a1 -> bool) -> 'a1 request -> 'a1 place -> 'a1 step

type 'text call = { asks_rightly : bool; from_a_page : bool; said : 'text list }

type entry =
| Comes_in
| Other_method
| Web_page
| Unknown_caller

val enter : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 call -> entry
