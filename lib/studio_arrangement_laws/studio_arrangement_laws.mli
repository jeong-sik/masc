
val fst : ('a1 * 'a2) -> 'a1

val snd : ('a1 * 'a2) -> 'a2



module Nat :
 sig
 end

type caller =
| A_keeper
| Somebody_else

type sharing =
| Shared
| Not_shared
| Cannot_read

type entry =
| Comes_in
| Stays_out
| Nobody_can_tell

val enters : caller -> sharing -> entry

type outcome =
| Done
| Nothing_happened
| Nobody_knows

type doing =
| Only_reads
| May_change

type came_back =
| Said_done
| Said_not_done
| Said_unsure
| Said_nothing

val told : doing -> came_back -> bool -> outcome

type ('phrase, 'revision) progress =
| Requested
| Proposed of 'phrase
| Applying of 'phrase
| Applied of 'phrase * 'revision
| Let_go of 'phrase option

type refusal =
| Another_selection
| Nothing_selected
| Nothing_there
| Not_asked_of_you
| No_longer_waiting
| Outside_the_range
| On_its_way
| Nothing_to_save

type turn =
| First_time
| Again

type ('phrase, 'revision) step =
| Say
| Keep of ('phrase, 'revision) progress
| Keep_once_checked of ('phrase, 'revision) progress
| Set_out of ('phrase, 'revision) progress * turn
| Refuse of refusal

val new_request :
  ('a1 -> 'a1 -> bool) -> ('a1 -> int * int) -> ('a1 * ('a2, 'a3) progress)
  option -> 'a1 -> ('a2, 'a3) step

val inside : (int * int) -> (int * int) list -> bool

val keeper_reads :
  ('a4 -> 'a4 -> bool) -> ('a1 -> 'a4) -> 'a4 -> ('a1 * ('a2, 'a3)
  progress) option -> ('a2, 'a3) step

val hand_in :
  ('a2 -> 'a2 -> bool) -> ('a4 -> 'a4 -> bool) -> ('a1 -> 'a4) -> ('a1 ->
  int * int) -> ('a2 -> (int * int) list) -> 'a4 -> ('a1 * ('a2, 'a3)
  progress) option -> 'a2 -> ('a2, 'a3) step

val let_it_go : ('a1 * ('a2, 'a3) progress) option -> ('a2, 'a3) step

val save_it : ('a1 * ('a2, 'a3) progress) option -> ('a2, 'a3) step

type 'phrase go =
| Send of 'phrase
| It_is_saved
| It_may_be_saved
| It_changed

val go_ahead : bool -> ('a1, 'a2) progress -> 'a1 go

type 'revision heard =
| Saved_as of 'revision
| Can_never_be_saved
| Was_not_saved
| No_answer

val after_saving : turn -> 'a1 -> 'a2 heard -> ('a1, 'a2) progress * outcome

val total : int list -> int

val take : int -> int list -> int * int

val firsts : int list list -> int

val fill : int -> int list list -> int list

val share : int -> int list list -> int list option

val widest : int list -> int

val carries : int -> int list list -> bool
