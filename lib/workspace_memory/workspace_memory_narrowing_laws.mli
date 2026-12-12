
val negb : bool -> bool

val fst : ('a1 * 'a2) -> 'a1

val snd : ('a1 * 'a2) -> 'a2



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
