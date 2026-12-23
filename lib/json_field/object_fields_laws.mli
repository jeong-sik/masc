
type 'a verdict =
| Exact
| Mismatch of 'a list * 'a list * 'a list

val mem : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool

val twice : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool

val unknown_names : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> 'a1 list

val repeated_names : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> 'a1 list

val missing_names : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> 'a1 list

val check :
  ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> 'a1 list -> 'a1 verdict
