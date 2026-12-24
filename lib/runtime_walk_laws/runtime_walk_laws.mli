
val negb : bool -> bool

val app : 'a1 list -> 'a1 list -> 'a1 list

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

type effect_reading =
| No_effect_observed
| Effect_attempted
| Observation_unavailable

type 'call report =
| Reached_outside
| Own_call of 'call
| Own_session_work of 'call
| Out_of_sight
| Nothing_ran
| Text_shown

type 'call seen = { reached : bool; unexplained : 'call list;
                    out_of_sight : bool; shown : bool }

val nothing_yet : 'a1 seen

val effect_of : 'a1 seen -> effect_reading

type turn = { callers_own_input : bool; goes_on : bool; step_saved : 
              bool; reading : effect_reading }

type resend =
| Same_request
| Smaller_request

val nothing_to_repeat : effect_reading -> bool

val may_resend : resend -> turn -> bool

val note : ('a1 -> 'a1 -> bool) -> 'a1 seen -> 'a1 report -> 'a1 seen

type failure = { settled_only_here : bool; another_may_serve : bool;
                 progress_saved : bool; new_turn_follows : bool;
                 untried_asked : bool; left_behind : effect_reading }

type 'runtime step =
| Ask of 'runtime * 'runtime list
| Nobody_to_ask
| Hand_over of 'runtime * 'runtime list
| Resume_here
| End_turn

val hand_over : ('a1 -> bool) -> failure -> 'a1 list -> 'a1 step -> 'a1 step

val next_step : ('a1 -> bool) -> failure -> 'a1 list -> 'a1 list -> 'a1 step
