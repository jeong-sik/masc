
val existsb : ('a1 -> bool) -> 'a1 list -> bool

val seek :
  ('a1 -> bool) -> 'a1 list -> 'a1 list -> (('a1 list * 'a1) * 'a1 list)
  option

val select : ('a1 -> bool) -> 'a1 list -> (('a1 list * 'a1) * 'a1 list) option

val pending : ('a1 -> bool) -> bool -> 'a1 list -> bool
