
val negb : bool -> bool

type issuer =
| Operator
| Scheduled
| Turn

type action =
| Cancel
| Transfer
| Acknowledge

val available : issuer -> bool -> bool

val keep : issuer -> action -> (unit -> bool) -> bool
