
val app : 'a1 list -> 'a1 list -> 'a1 list

val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list

val newest_that_fit :
  ('a2 -> 'a1 -> 'a2 option) -> 'a2 -> 'a1 list -> 'a1 list * 'a1 list

val held :
  ('a2 -> 'a1 -> 'a2 option) -> ('a1 -> 'a1) -> 'a2 -> 'a1 list -> 'a1 list
