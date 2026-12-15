
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

type issuer =
| Operator
| Scheduled
| Turn

type action =
| Cancel
| Transfer
| Acknowledge

(** val available : issuer -> bool -> bool **)

let available owner evicted =
  match owner with
  | Operator -> negb evicted
  | Scheduled -> false
  | Turn -> false

(** val keep : issuer -> action -> (unit -> bool) -> bool **)

let keep who what paused =
  match what with
  | Cancel ->
    (match who with
     | Operator -> true
     | Scheduled -> false
     | Turn -> true)
  | Transfer -> true
  | Acknowledge ->
    (match who with
     | Operator -> true
     | Scheduled -> true
     | Turn -> paused ())
