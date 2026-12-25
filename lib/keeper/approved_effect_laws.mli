
val negb : bool -> bool



type 'result progress =
| Unspent
| Spent of 'result option

type 'call maker =
| Host_makes of 'call
| Keeper_makes

type ('call, 'reason) stored =
| Readable of 'call
| Unreadable of 'reason

type ('result, 'held, 'call, 'reason) step =
| Tell of 'result
| Write of 'held
| Start of 'call
| Refuse of 'reason
| Look_back of ('call, 'reason) stored
| Leave

val visit :
  'a1 progress -> 'a2 option -> ('a3, 'a4) stored maker -> ('a1, 'a2, 'a3,
  'a4) step

type ('ending, 'reason) outcome =
| Not_started of 'reason
| Ended of 'ending
| Unknown of 'reason

type spend =
| Spent_by_this_write
| Spent_before

val known : spend -> ('a1, 'a2) outcome -> ('a1, 'a2) outcome

type fate =
| Done
| Close
| Wait

val keeps_unused : bool -> bool -> bool -> bool

val after_the_turn : 'a1 progress -> 'a2 maker -> bool -> fate
