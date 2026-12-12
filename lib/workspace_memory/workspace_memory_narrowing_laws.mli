
val negb : bool -> bool

val fst : ('a1 * 'a2) -> 'a1

val snd : ('a1 * 'a2) -> 'a2



module Nat :
 sig
 end

val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list



type wake =
| Commit
| Tick

val combine_wake : wake -> wake -> wake

type word =
| Sized
| Unsized
| Unusable
| Overdue
| Quiet

type chain =
| Fresh
| Sized_only
| Other

val refused : word -> bool

val has_word : word -> bool

val size_evidence : word -> bool

val free_for_walk : ('a1 -> bool) -> 'a1 list -> 'a1 list

val all_refused : ('a1 -> bool) -> 'a1 list -> bool

val refusal_marks : ('a1 * word) list -> 'a1 list

type disposition =
| Wait_for_tick
| Keep_place
| Keep_single
| Divide of chain

val descend : chain -> word list -> chain

val decide_unanswered : bool -> bool -> chain -> word list -> disposition

val remember_size : chain -> bool

val rest_after :
  ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> 'a1 list option

val within : int option -> int -> bool

val take_request :
  ('a1 -> 'a1 -> bool) -> int option -> 'a1 list -> 'a1 list -> 'a1 list
  option

val halves : 'a1 list -> 'a1 list * 'a1 list

val in_pool : wake -> bool -> bool -> bool

val request_cap : bool -> int option -> 'a1 list -> int option

val may_publish : ('a1 -> 'a1 -> bool) -> bool -> 'a1 -> 'a1 -> bool

val lane_at_rest : ('a1 -> bool) -> ('a1 -> bool) -> 'a1 list -> bool
