
val negb : bool -> bool



module Nat :
 sig
 end

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val root_from : ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1 * int) option -> int

type scan_error =
| Misaligned
| Unreadable

val retry_from_start : int -> scan_error -> bool

type ('session, 'bundle) line =
| Invalid
| Metadata
| Closed of 'session * 'bundle list * 'bundle list
| Reset of 'session * 'session * 'bundle list

val roots : ('a1 -> 'a2 -> 'a3) -> ('a1, 'a2) line -> 'a3 list

val sweep_row :
  ('a1 -> 'a2 -> 'a3) -> 'a3 list -> ('a1, 'a2) line -> 'a3 list option

val take_lock : bool -> bool -> bool

val allow_sweep : bool -> bool -> bool -> bool

type 'i coverage =
| First
| Entire of int
| Inside of int * 'i

val consistent : 'a1 coverage -> int -> bool

val needs_row : 'a1 coverage -> bool

val usable : 'a1 coverage -> int -> bool -> bool

val resume : 'a1 coverage -> int -> 'a1 option

val advance : int -> int -> 'a1 -> 'a1 -> bool -> int * 'a1

type ('o, 'm) opening =
| Seen of 'o * 'm
| Uncertain of 'o
| Absent

val passed : ('a1, 'a2) opening -> ('a1, 'a2) opening

val split : ('a1, 'a2) opening -> bool -> 'a1 option * 'a2 option

val earlier : int -> int -> bool

type boundary =
| More
| Found_close
| Moved

val replay_boundary : int -> int -> bool -> boundary

val cut : int -> int -> int -> int

val attribute : bool -> 'a1 list -> 'a1 list -> 'a1 list * 'a1 list

type admission =
| Read_rows
| Wrong_file
| Lost

val check_cursor :
  ('a2 -> 'a2 -> bool) -> 'a2 -> 'a2 option -> 'a1 coverage -> int ->
  admission

val same_partition : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 -> bool -> bool

val legacy_turn : bool -> bool list -> bool

module Collector :
 sig
  val start :
    ('a1 -> 'a1 -> bool) -> 'a1 -> (('a1 * int) * 'a2 coverage) option ->
    bool -> int * bool
 end
