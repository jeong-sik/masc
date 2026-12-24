
val fst : ('a1 * 'a2) -> 'a1

val snd : ('a1 * 'a2) -> 'a2



module Nat :
 sig
 end

type ('request, 'mark, 'judgment) held =
| Waiting of 'request
| Judged of 'mark * 'judgment

type ('request, 'mark, 'judgment) sight =
| Sees of ('request, 'mark, 'judgment) held option
| Unsure

type caller =
| The_operator
| Somebody_else

type ('request, 'judgment) call =
| Judge_this of caller * 'request * int * int * 'judgment * int
| What_came_of_it
| Here_is_the_judgment of 'judgment * int * int
| Does_it_still_fit of int * int * 'judgment * int

type refusal =
| Only_the_operator_asks
| Another_input
| Nobody_asked
| Another_judgment
| Too_large_to_tell
| Cannot_tell

type ('request, 'mark, 'judgment) step =
| Say of ('request, 'mark, 'judgment) held option
| Write of ('request, 'mark, 'judgment) held
| Refuse of refusal

type written =
| Safely_on_disk
| In_doubt

type ('request, 'mark, 'judgment) reply =
| Says of ('request, 'mark, 'judgment) held option
| Refuses of refusal

val first_step :
  ('a1 -> 'a2) -> ('a2 -> 'a2 -> bool) -> ('a3 -> 'a3 -> bool) -> ('a1, 'a2,
  'a3) sight -> ('a1, 'a3) call -> ('a1, 'a2, 'a3) step

val after_write :
  written -> ('a1, 'a2, 'a3) held -> ('a1, 'a2, 'a3) reply * ('a1, 'a2, 'a3)
  sight

val still_to_list :
  ('a1 -> 'a1 -> bool) -> 'a1 option -> ('a1 * 'a2) list -> ('a1 * 'a2) list

val what_fits : int -> int -> ('a1 * int) list -> ('a1 * int) list

val fill : int -> int -> bool -> ('a1 * int) list -> 'a1 list

val page :
  ('a1 -> 'a1 -> bool) -> int -> int -> 'a1 option -> ('a1 * int) list -> 'a1
  list
