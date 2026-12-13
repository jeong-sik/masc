
val negb : bool -> bool

val fst : ('a1 * 'a2) -> 'a1

val snd : ('a1 * 'a2) -> 'a2



val eqb : bool -> bool -> bool

module Nat :
 sig
 end

val fold_left : ('a1 -> 'a2 -> 'a1) -> 'a2 list -> 'a1 -> 'a1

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

module Opening :
 sig
  type stop =
  | Diverged
  | Lost
  | Bad_memory
  | Unwritable
  | Raised

  val permitted : stop -> bool

  type ('a, 'b) evidence =
  | Absent
  | Damaged of 'a
  | Readable of 'b
  | Unconfirmed

  type 'b startup =
  | Start
  | Restore of 'b
  | Unreadable
  | Retry

  val boot : ('a1, 'a2) evidence -> 'a2 startup

  type ('a, 'b) adoption =
  | From_start of 'a option
  | Continue of 'b
  | No_write

  val adopt : ('a1, 'a2) evidence -> ('a1, 'a2) adoption

  type 't inspection =
  | Mismatch
  | Rejected
  | Checked of 't

  val inspect :
    ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> (unit -> 'a2 option) -> 'a2
    inspection
 end

module Sampling :
 sig
  type leaf =
  | Gone
  | Appeared
  | Obstructed

  type ('a, 'e) observation =
  | Found of 'a
  | Empty
  | Changed
  | Fault of 'e

  val miss : leaf -> bool -> 'a2 -> ('a1, 'a2) observation

  val poll : (int -> ('a1, 'a2) observation) -> int -> ('a1, 'a2) observation
 end

module Clock :
 sig
  type problem =
  | Row_time
  | First_seen
  | Last_seen

  val boot :
    ('a1 -> bool) -> 'a1 -> ('a2, 'a3) Opening.evidence -> 'a3 Opening.startup

  val inspect :
    ('a1 -> bool) -> ('a2 -> 'a1) -> ('a2 -> 'a1) -> 'a2 list -> problem
    option

  val check :
    ('a1 -> bool) -> ('a2 -> 'a1) -> ('a2 -> 'a1) -> 'a1 -> 'a2 list ->
    problem option
 end

module Inheritance :
 sig
  val extend :
    ('a1 -> 'a1 -> 'a1) -> ('a1 -> 'a1 -> 'a1) -> ('a1 * 'a1) -> ('a1 * 'a1)
    -> 'a1 * 'a1

  val expected :
    ('a1 -> 'a1 -> 'a1) -> ('a1 -> 'a1 -> 'a1) -> 'a1 -> bool -> ('a1 * 'a1)
    list -> ('a1 * 'a1) option

  val accepts :
    ('a1 -> bool) -> ('a1 -> 'a1 -> bool) -> 'a1 -> (unit -> 'a1 option) ->
    bool

  val check :
    ('a1 -> bool) -> ('a1 -> bool) -> bool -> 'a1 list -> Clock.problem option
 end
