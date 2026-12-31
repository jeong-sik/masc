
val app : 'a1 list -> 'a1 list -> 'a1 list

val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list

type escape =
| The_operator_stops
| An_answer_does_not_fit
| No_decision_came
| The_request_does_not_fit
| The_story_does_not_fit

val escapes : escape list

type decides =
| Goes_on
| Stops
| Never_came

type answered =
| A_story
| A_picture
| A_declaration
| A_decision of decides
| A_next_story

val ends_as : answered -> escape

type 'decision ending =
| As_decided of 'decision
| By_escape of escape

type ('table, 'reason) measured =
| Fits of 'table
| Too_long of 'reason

type ('table, 'write, 'reason) kept =
| Written of 'write * 'table
| Not_written of 'reason

val ending_of : ('a1 -> 'a2 option) -> 'a1 -> escape -> 'a2 ending

val ends : ('a1 -> 'a2 option) -> 'a1 -> 'a2 ending list

val first_misfit :
  ('a1 -> 'a3 ending -> 'a2 option) -> 'a1 -> 'a3 ending list -> 'a2 option

val takes :
  ('a1 -> 'a4 option) -> ('a1 -> bool) -> ('a1 -> 'a2 -> ('a1, 'a3) measured)
  -> ('a1 -> 'a4 ending -> 'a3 option) -> 'a1 -> 'a2 -> ('a1, 'a3) measured

val written_or_not :
  ('a1 -> 'a4 option) -> ('a1 -> bool) -> ('a1 -> 'a2 -> ('a1, 'a3) measured)
  -> ('a1 -> 'a4 ending -> 'a3 option) -> 'a1 -> 'a2 -> ('a1, 'a2, 'a3) kept

val end_it :
  ('a1 -> 'a4 option) -> ('a1 -> bool) -> ('a1 -> 'a2 -> ('a1, 'a3) measured)
  -> ('a1 -> 'a4 ending -> 'a3 option) -> ('a4 ending -> 'a2) -> 'a1 ->
  answered -> ('a1, 'a2, 'a3) kept

val keep :
  ('a1 -> 'a4 option) -> ('a1 -> bool) -> ('a1 -> 'a2 -> ('a1, 'a3) measured)
  -> ('a1 -> 'a4 ending -> 'a3 option) -> ('a4 ending -> 'a2) -> 'a1 ->
  answered -> 'a2 -> ('a3 -> 'a2 option) -> ('a1, 'a2, 'a3) kept

val maybe : 'a1 option -> 'a1 list

val listed :
  bool -> 'a1 option -> 'a1 option -> 'a1 list -> 'a1 option -> 'a1 option ->
  'a1 option -> 'a1 list

type 'request listing =
| Sends of 'request list
| Blocked

val as_far_as_fits : ('a1 list -> bool) -> 'a1 list -> 'a1 list -> 'a1 list

val sent : ('a1 list -> bool) -> 'a1 list -> 'a1 listing

val most_rounds : (int -> bool) -> int -> int
