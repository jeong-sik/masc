
val existsb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

type call =
| C_script
| C_music
| C_reminder
| C_desk
| C_guest
| C_other

type reason =
| R_ready
| R_now
| R_desk
| R_fill

type value =
| V_id
| V_number
| V_yes
| V_reason of reason
| V_private

type word =
| W_script
| W_revision
| W_channel
| W_start
| W_stop
| W_reason
| W_unfilled
| W_panel
| W_requests
| W_story

val tells : call -> reason -> bool

val asked : call -> reason -> word list

val why : call -> value -> word list

val words : call -> value -> word list

val fits : word -> value -> bool

val said : call -> (word -> value) -> word list

type receipt =
| T_own
| T_other
| T_none

type status =
| S_kept
| S_refused
| S_another

type answer =
| A_no_line
| A_nothing
| A_said of status * receipt

type outcome =
| O_arrived
| O_taken_for_another
| O_refused
| O_unknown
| O_never_left

val learned : answer -> outcome

val unsent_yet : bool -> outcome -> bool

type instruction =
| Keep_waiting
| Send
| Omit_story

type release =
| Leave
| Original
| Without_story

val release_call : instruction -> bool -> bool -> bool -> release

val batch : ('a1 -> string) -> 'a1 list -> string list -> int -> 'a1 list

type dispatch =
| No_controller
| Reconsider
| Select_calls

val before_batch : bool -> bool -> bool -> dispatch

val after_batch : bool -> bool -> bool -> bool
