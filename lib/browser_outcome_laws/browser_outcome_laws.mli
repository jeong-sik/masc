
val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

type run_end =
| Never_started
| Refused_before
| Space_not_opened
| Cut_off
| Not_readable
| Threw

val nothing_ran : run_end -> bool

type told =
| Nothing_done
| Not_known

val without_a_result : run_end -> told

type word =
| It_went_through
| It_threw
| No_word

type moved =
| Done
| Done_in_part
| Move_not_known

val after_a_move : word -> bool -> bool -> moved

val after_a_new_tab : word -> bool -> bool -> moved

type tabs_read =
| Tabs of string list
| Tabs_unread

val after_a_new_tab_threw : tabs_read -> tabs_read -> told

val after_a_page_refusal : bool option -> told

type stopped =
| After_an_effect
| In_an_effect
| Before_any_effect

val after_a_stop : bool -> bool -> stopped

type finishing =
| Working
| End_not_known
| Ended

val when_the_end_is_sent : finishing

val after_the_end_failed : run_end -> finishing

type need =
| Only_facts
| The_page

val still_admitted : finishing -> need -> bool

val may_send_the_end : finishing -> bool
