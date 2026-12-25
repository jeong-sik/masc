
val negb : bool -> bool

val length : 'a1 list -> int

module Nat :
 sig
 end

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

type 'answer kept = { kp_question : string; kp_answer : 'answer;
                      kp_until : int }

val is_to : string -> 'a1 kept -> bool

val fresh : int -> 'a1 kept -> bool

val recalled : int -> string -> 'a1 kept list -> 'a1 option

val all_but_last : 'a1 list -> 'a1 list

val others : int -> string -> 'a1 kept list -> 'a1 kept list

val with_a_place : int -> 'a1 list -> 'a1 list

val with_answer :
  int -> int -> string -> 'a1 -> int -> 'a1 kept list -> 'a1 kept list

type 'login said =
| Gave of 'login * string * int
| Turned_away of 'login * int

type step =
| Use of string
| Ask
| Wait

val next : ('a1 -> 'a1 -> bool) -> int -> 'a1 -> 'a1 said option -> step

val used_for : int -> int -> int -> int -> int

val without_token : string -> 'a1 said option -> 'a1 said option
