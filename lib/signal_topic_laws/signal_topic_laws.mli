
val negb : bool -> bool



val existsb : ('a1 -> bool) -> 'a1 list -> bool

type 'word level =
| Word of 'word
| Any

type 'word filter = { levels : 'word level list; below : bool }

type 'word topic = { words : 'word list; brokers_own : bool }

val fits : ('a1 -> 'a1 -> bool) -> 'a1 level -> 'a1 -> bool

val covers :
  ('a1 -> 'a1 -> bool) -> 'a1 level list -> bool -> 'a1 list -> bool

val starts_with_a_wildcard : 'a1 filter -> bool

val asks_for : ('a1 -> 'a1 -> bool) -> 'a1 filter -> 'a1 topic -> bool

val wanted : ('a1 -> 'a1 -> bool) -> 'a1 filter list -> 'a1 topic -> bool
