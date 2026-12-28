
module Nat =
 struct
 end

type stage =
| Idle
| Recording
| Superseded

(** val reset : stage -> stage **)

let reset = function
| Idle -> Idle
| Recording -> Superseded
| Superseded -> Superseded

(** val due : stage -> bool -> bool -> bool -> int -> int -> bool **)

let due s live first approved at_or_after now =
  match s with
  | Idle -> (&&) ((&&) ((&&) live first) approved) ((<=) at_or_after now)
  | Recording -> false
  | Superseded -> false

(** val working : stage -> bool **)

let working = function
| Idle -> false
| Recording -> true
| Superseded -> false

(** val may_finish : stage -> bool -> bool **)

let may_finish s same =
  (&&) (working s) same

(** val failures : int -> int -> int **)

let failures limit previous =
  Stdlib.Int.min limit (Stdlib.Int.succ previous)

(** val pause : int -> int -> int -> int **)

let pause base limit count =
  Stdlib.Int.min limit (( * ) count base)
