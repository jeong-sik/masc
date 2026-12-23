
val negb : bool -> bool

val fst : ('a1 * 'a2) -> 'a1

val app : 'a1 list -> 'a1 list -> 'a1 list

val sub : int -> int -> int

module Nat :
 sig
  val leb : int -> int -> bool
 end

val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

type 'key deed =
| Press of 'key
| Release of 'key
| Run of int

type 'key refusal =
| No_keys
| Hold_out_of_range
| Frames_out_of_range
| Held_longer_than_the_call
| No_such_key of 'key

type 'key pressing =
| Do_all of 'key deed list
| Refused of 'key refusal

val tap_each : int -> int -> 'a1 list -> 'a1 deed list

val hold_together : int -> int -> 'a1 list -> 'a1 deed list

val in_range : int -> int -> bool

val press :
  int -> bool -> int -> int -> ('a1 -> bool) -> 'a1 list -> 'a1 pressing

type ('id, 'image) disks = { inside : 'id; written : 'image;
                             shelf : ('id * 'image) list }

type ('machine, 'id, 'image) step =
| Back_up
| Go_on_with of 'machine * ('id, 'image) disks

val kept : ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1 * 'a2) list -> 'a2 option

val without :
  ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1 * 'a2) list -> ('a1 * 'a2) list

val put_in :
  ('a1 -> 'a1 -> bool) -> 'a1 -> 'a2 -> ('a1, 'a2) disks -> ('a1, 'a2) disks

val change :
  ('a2 -> 'a2 -> bool) -> 'a2 -> 'a3 -> ('a2, 'a3) disks option ->
  ('a3 * ('a1 -> ('a1, 'a2, 'a3) step list)) option

val announced : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> 'a1 option
