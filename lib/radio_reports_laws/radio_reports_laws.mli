
val negb : bool -> bool

val app : 'a1 list -> 'a1 list -> 'a1 list

module Nat :
 sig
 end

val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list

val flat_map : ('a1 -> 'a2 list) -> 'a1 list -> 'a2 list

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

val holds : int -> int -> int -> bool

val just_sent : int -> int -> int -> int -> int -> int -> bool

val known : int list -> int -> bool

val one_of_each : int list -> int list list -> int list option

val heads : int list list -> int list

val tails : int list list -> int list list

val in_rounds : int list -> int list list -> int list

val visited : int list -> int list list -> int list

val elsewhere : int list -> int list list -> int list

val turned : int -> int list -> int list

val local_order : int -> int list -> int list list -> int list

type reading = { rd_place : int; rd_warmth : int }

val colder : reading -> reading -> bool

val coldest : reading -> reading list -> reading

val warmest : reading -> reading list -> reading

val extremes : reading list -> (reading * reading) option
