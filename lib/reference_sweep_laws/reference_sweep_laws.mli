
val length : 'a1 list -> int

val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list

val rev_append : 'a1 list -> 'a1 list -> 'a1 list

type verdict =
| Named
| Just_written
| Forgotten

val mark :
  ('a1 -> 'a2 -> bool) -> ('a1 -> 'a2 -> 'a2) -> ('a1 -> 'a1 list) -> 'a1
  list -> 'a1 list -> 'a2 -> 'a1 list * 'a2

val follow :
  ('a1 -> 'a2 -> bool) -> ('a1 -> 'a2 -> 'a2) -> ('a1 -> 'a1 list) -> int ->
  'a1 list -> 'a2 -> 'a2

val reached :
  'a2 -> ('a1 -> 'a2 -> bool) -> ('a1 -> 'a2 -> 'a2) -> ('a1 -> 'a1 list) ->
  'a3 list -> 'a1 list -> 'a2

val judge :
  ('a1 -> 'a2 -> bool) -> ('a3 -> 'a1) -> ('a3 -> bool) -> 'a2 -> 'a3 ->
  verdict

val verdicts :
  'a2 -> ('a1 -> 'a2 -> bool) -> ('a1 -> 'a2 -> 'a2) -> ('a3 -> 'a1) -> ('a3
  -> bool) -> ('a1 -> 'a1 list) -> 'a3 list -> 'a1 list -> ('a3 * verdict)
  list
