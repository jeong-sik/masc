
val fst : ('a1 * 'a2) -> 'a1

val snd : ('a1 * 'a2) -> 'a2

module Nat :
 sig
 end

type 'd image = int * 'd

val matches : ('a1 -> 'a1 -> bool) -> 'a1 image -> 'a1 image -> bool

type resolution =
| Reuse
| Replay
| Conflict
| Invalid_revision

val recover :
  ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 image -> 'a1 image -> resolution

module Tail :
 sig
  val accepts : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> bool
 end
