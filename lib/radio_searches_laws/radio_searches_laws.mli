
val negb : bool -> bool

val length : 'a1 list -> int

val app : 'a1 list -> 'a1 list -> 'a1 list

module Nat :
 sig
 end

val firstn : int -> 'a1 list -> 'a1 list

val concat : 'a1 list list -> 'a1 list

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

type 'service known = { kn_from : 'service; kn_typed : bool; kn_rests : bool }

type 'service wanted =
| From_all
| From_one of 'service

val by_name : bool -> 'a1 known list -> bool

val offers : ('a1 -> 'a1 -> bool) -> bool -> 'a1 -> 'a1 known -> bool

val offered : ('a1 -> 'a1 -> bool) -> bool -> 'a1 -> 'a1 known list -> int

val is_asked :
  ('a1 -> 'a1 -> bool) -> bool -> int -> 'a1 known list -> 'a1 wanted -> 'a1
  -> bool

val asked :
  ('a1 -> 'a1 -> bool) -> bool -> int -> 'a1 known list -> 'a1 wanted -> 'a1
  list -> 'a1 list

val distinct : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list

val listed : ('a1 -> 'a1 -> bool) -> int -> 'a1 list -> 'a1 list -> 'a1 list

type ('recording, 'song) found = { fo_song : 'song;
                                   fo_recording : 'recording option }

val together :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) found -> ('a1, 'a2) found -> bool

val belongs :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) found -> ('a1, 'a2) found list -> bool

val with_it :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) found -> ('a1, 'a2) found list list ->
  ('a1, 'a2) found list

val without_it :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) found -> ('a1, 'a2) found list list ->
  ('a1, 'a2) found list list

val joined :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) found -> ('a1, 'a2) found list list ->
  ('a1, 'a2) found list list

val choices :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) found list -> ('a1, 'a2) found list list

val first_known : ('a1 -> 'a2 option) -> 'a1 list -> 'a2 option

val chart_page : bool -> bool -> int -> int -> bool

val chart_song : bool -> bool -> bool

val numbered : int -> 'a1 list -> (int * 'a1) list

val candidates : bool -> 'a1 list -> 'a1 list

val alternating : 'a1 list -> 'a1 list -> 'a1 list

val unchanged : bool -> bool -> bool -> bool -> bool -> bool

val same_queue : bool -> bool -> bool
