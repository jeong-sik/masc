
val negb : bool -> bool

type comparison =
| Eq
| Lt
| Gt

module Nat :
 sig
 end

module Pos :
 sig
 end

module Z :
 sig
 end

type numbered =
| Already of int
| Next of int

val number :
  ('a1 -> 'a1 -> bool) -> int -> (int * 'a1) list -> 'a1 -> numbered

type share = { parts : int; whole : int }

val too_large : int

val fits : share -> bool

val at_most : share -> share -> bool

type verdict =
| Kept
| Broken of int list
| Not_measured
| Not_comparable

val inside : share option -> share option -> share -> bool

val places_outside :
  share option -> share option -> int -> share list -> int list

val bounds_fit : share option -> share option -> bool

val held : share option -> share option -> share list -> verdict

type release_kind =
| First
| Same
| Patch
| Minor
| Major

type version = { major : int; minor : int; patch : int }

val next : version option -> release_kind -> version option

type thing =
| A_name
| A_promise
| A_part
| A_page
| A_choice

type ('key, 'text) piece = { what : thing; called : 'key; says : 'text }

val same_thing : thing -> thing -> bool

val same_piece :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) piece -> ('a1, 'a2) piece -> bool

val is_there :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) piece list -> ('a1, 'a2) piece -> bool

val reads_the_same :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) piece list ->
  ('a1, 'a2) piece -> bool

val is_missed :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) piece list ->
  ('a1, 'a2) piece -> bool

val asks_for_more :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) piece list ->
  ('a1, 'a2) piece -> bool

val is_new :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) piece list -> ('a1, 'a2) piece -> bool

val holds_the_same :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) piece list ->
  ('a1, 'a2) piece list -> bool

val breaks :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) piece list ->
  ('a1, 'a2) piece list -> bool

val adds :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) piece list -> ('a1, 'a2) piece list ->
  bool

val kind :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) piece list
  option -> ('a1, 'a2) piece list -> release_kind
