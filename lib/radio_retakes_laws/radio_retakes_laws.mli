
module Nat :
 sig
 end

type stage =
| Idle
| Recording
| Superseded

val reset : stage -> stage

val due : stage -> bool -> bool -> bool -> int -> int -> bool

val working : stage -> bool

val may_finish : stage -> bool -> bool

val failures : int -> int -> int

val pause : int -> int -> int -> int
