
type ('choice, 'reason) outcome =
| Drift of 'choice
| Matched
| Explained of 'reason * 'reason list
| Unexplained

val accepted : ('a1, 'a2) outcome -> bool

val validate_match : 'a3 option -> ('a1, 'a2) outcome -> ('a1, 'a2) outcome

val assess :
  ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> 'a1 -> (unit -> 'a2 list) -> ('a1,
  'a2) outcome
