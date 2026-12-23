
val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

type run_end =
| Never_started
| Refused_before
| Space_not_opened
| Process_left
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

type 'receipt finishing =
| Working
| End_not_known
| Ended of bool * 'receipt

val when_the_end_is_sent : 'a1 finishing

val after_the_end_failed : run_end -> 'a1 finishing

type need =
| Only_facts
| The_page

val still_admitted : 'a1 finishing -> need -> bool

val may_send_the_end : 'a1 finishing -> bool

type 'space claim_run =
| Ego_answered of bool * 'space
| No_answer of run_end

type 'space claimed =
| Claimed of 'space
| Not_confirmed of told

val after_a_claim : 'a1 claim_run -> 'a1 claimed

val is_looked_up_again : told -> bool

type sighting =
| Listed_as_the_agents
| Listed_as_the_operators
| No_longer_listed
| Not_learned

val is_followed_by_a_look : run_end -> bool

type fate =
| Goes_on
| Its_space_is_gone
| Its_space_is_the_operators
| Its_end_is_not_known

val after_a_command : 'a1 finishing -> sighting -> fate
