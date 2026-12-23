
val app : 'a1 list -> 'a1 list -> 'a1 list

val fold_left : ('a1 -> 'a2 -> 'a1) -> 'a2 list -> 'a1 -> 'a1

type ('t, 'n) turn = { trace : 't; number : 'n }

type ('t, 'n) mark = { next_turn : ('t, 'n) turn; chat_end : 'n }

type ('t, 'n) place = { in_turn : ('t, 'n) turn option; in_chat : 'n option }

type ('t, 'n, 'w) line =
| Started
| Started_midway
| Cleared of ('t, 'n) mark * 'w list
| Entered of 'w list

val opens : ('a1, 'a2, 'a3) line -> bool

val every_line :
  ('a1, 'a2, 'a3) line option list -> ('a1, 'a2, 'a3) line list option

val whole :
  ('a1, 'a2, 'a3) line option list -> ('a1, 'a2, 'a3) line list option

val first_lines : bool -> ('a1, 'a2) mark -> ('a1, 'a2, 'a3) line list

val start_after :
  ('a1, 'a2) mark option -> ('a1, 'a2, 'a3) line -> ('a1, 'a2) mark option

val start_of : ('a1, 'a2, 'a3) line list -> ('a1, 'a2) mark option

val ran_since :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> 'a1 -> ('a1, 'a2) turn ->
  ('a1, 'a2) turn -> bool

val shown :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> 'a1 -> ('a1, 'a2) mark
  option -> ('a1, 'a2) place -> bool

type 'w known = { here : 'w list; earlier : 'w list }

val know : 'a3 -> 'a3 known -> ('a1, 'a2, 'a3) line -> 'a3 known

val known_of : 'a3 -> ('a1, 'a2, 'a3) line list -> 'a3 known

val kept_by_a_clear : 'a3 -> bool -> ('a1, 'a2, 'a3) line list -> 'a3 list

val late_writers :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> 'a3 -> 'a1 -> ('a1, 'a2)
  place -> ('a1, 'a2, 'a3) line list -> 'a3 list
