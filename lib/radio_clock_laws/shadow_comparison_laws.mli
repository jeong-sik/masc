
type ('choice, 'reason) outcome =
| Drift of 'choice
| Matched
| Explained of 'reason * 'reason list
| Unexplained

val accepted : ('a1, 'a2) outcome -> bool

val assess :
  ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> 'a1 -> (unit -> 'a2 list) -> ('a1,
  'a2) outcome
