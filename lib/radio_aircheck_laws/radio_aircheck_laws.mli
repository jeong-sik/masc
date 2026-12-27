
val negb : bool -> bool



module Nat :
 sig
 end

val window : int

val complete : bool -> bool -> bool -> bool -> bool

val own_voice : bool -> bool -> bool -> bool -> bool -> bool

type bounds =
| Incomplete
| Reversed
| Recorded of int * int

val interval : int option -> int option -> bounds

val inside : int -> int option -> int -> bool

val retained : bool -> int -> int -> bool

val linked : int -> int list -> bool

val feedback : bool -> bool -> bool -> bool

type access =
| Elsewhere
| Forbidden
| Still_live
| Not_completed
| Shared
| Personal

val read_report :
  bool -> bool -> bool -> bool -> bool -> bool -> bool -> bool -> access

val offer_report : bool -> bool -> bool -> bool -> bool

type edit =
| No_line
| Unchanged
| Conflict
| Save

val edit_note : bool -> bool -> int -> int -> edit
