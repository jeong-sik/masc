
val negb : bool -> bool



val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

val visible : bool -> ('a1 -> bool) -> 'a1 list -> bool

val uncovered : ('a1 -> bool) -> ('a1 -> bool) -> 'a1 list -> bool

val needed :
  bool -> bool -> ('a1 -> bool) -> ('a1 -> bool) -> 'a1 list -> bool
