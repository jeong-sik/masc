
type 'e worker =
| No_worker
| Working
| Ended_here of 'e

val end_to_settle :
  ('a1 -> 'a2) -> 'a2 worker -> 'a1 -> 'a2 option -> 'a2 option
