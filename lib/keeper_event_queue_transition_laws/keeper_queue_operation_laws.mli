
val negb : bool -> bool



val existsb : ('a1 -> bool) -> 'a1 list -> bool

type issuer =
| Operator
| Scheduled
| Turn

type action =
| Cancel
| Transfer
| Acknowledge
| Complete

val accepts : issuer -> action -> bool -> bool

val keep : issuer -> bool

val available : issuer -> bool -> bool

val retired : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool
