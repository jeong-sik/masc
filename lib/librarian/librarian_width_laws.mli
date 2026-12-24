
module Nat :
 sig
 end

type width =
| All
| Units of int
| Items of int

type offered = { units : int; head_items : int }

type passed =
| Whole_units of int
| Head_items of int

type range = { size : int; remaining : int }

type memory = { unit_ranges : range list; item_ranges : range list }

val empty : memory

val wider : offered -> bool

val passed_count : offered -> bool -> passed

val push : range list -> int -> range list

val refused : memory -> width -> offered -> memory

val sub : range list -> int -> range list

val committed : memory -> passed -> memory

val limit : range -> int

val next : memory -> width

val within : int -> width -> width

val checked_end : int -> int -> int -> int option

val checked_past :
  ('a1 -> (int * int) option) -> int -> int -> 'a1 list -> int option
