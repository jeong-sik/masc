
val negb : bool -> bool



type 'writer route_to =
| Unavailable
| Use of 'writer
| Reserve

val route : bool -> 'a1 option -> (unit -> bool) -> 'a1 route_to

val start : bool -> (unit -> bool) -> bool

type miss =
| Table_closed
| Not_registered

val explain : bool -> miss

val detach : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> bool

type 'writer retirement =
| Protected
| Release
| Wait of 'writer

val removal : bool -> 'a1 option -> 'a1 retirement

val first_answer : 'a1 option -> (unit -> 'a1 option) -> 'a1 option

type ('stop, 'line) recovery =
| Append_unconfirmed of 'stop
| Snapshot_pending of 'line

val recovery_stop : 'a1 -> ('a1, 'a2) recovery -> 'a1

val recovered_line : ('a1, 'a2) recovery -> 'a2 option

module Owner :
 sig
  type ('key, 'writer) work =
  | Start of 'writer
  | Retire of 'key * 'writer

  type ('key, 'writer) action =
  | Run of 'writer
  | Wait of 'key * 'writer
  | Abort of 'writer
  | Release of 'key

  val route : bool -> ('a1, 'a2) work -> ('a1, 'a2) action

  val eligible : bool -> bool -> (unit -> bool) -> bool

  val cleanup : ('a1, 'a2) work -> ('a1, 'a2) Either.t
 end
