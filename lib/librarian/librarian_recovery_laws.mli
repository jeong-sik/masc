
val negb : bool -> bool

val fst : ('a1 * 'a2) -> 'a1

val snd : ('a1 * 'a2) -> 'a2

val eqb : bool -> bool -> bool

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

module Receipt :
 sig
  val check : ('a1 -> 'a1 -> bool) -> int -> 'a1 -> int -> 'a1 option -> bool

  val baseline : ('a1 -> 'a1 -> bool) -> 'a1 image -> int -> 'a1 image -> bool
 end

module Row :
 sig
  type point =
  | Origin
  | Complete of int
  | Inside of int

  type cause =
  | Direct
  | Answer of bool
  | Adoption of bool
  | Checkpoint
  | Skip of bool * bool

  type effects = { facts : bool; notes : bool; promotions : bool }

  val facts : effects -> bool

  val notes : effects -> bool

  val promotions : effects -> bool

  type fault =
  | Bad_sequence
  | Bad_position
  | Bad_effects
  | Bad_snapshot

  val position : point -> int -> bool

  val first : point -> bool

  val place : cause -> point -> int -> bool

  val empty : effects -> bool

  val allowed : cause -> effects -> bool

  val digest : cause -> effects -> bool -> bool

  val check : int -> cause -> effects -> bool -> point -> int -> fault option
 end

module Snapshot :
 sig
  type 'a presence =
  | Missing
  | Present of 'a
  | Uncertain

  val read : bool -> 'a1 option -> 'a1 presence

  val confirm : ('a1 -> 'a1 -> bool) -> 'a1 -> bool -> 'a1 option -> bool
 end
