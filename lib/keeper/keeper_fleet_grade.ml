type t =
  | Fleet_ok
  | Fleet_degraded
  | Fleet_blocked

let wire_name = function
  | Fleet_ok -> "ok"
  | Fleet_degraded -> "degraded"
  | Fleet_blocked -> "blocked"

