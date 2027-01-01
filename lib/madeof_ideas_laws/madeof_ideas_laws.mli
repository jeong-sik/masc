type slot =
| One
| Two
| Three

type round =
| Forwards
| Backwards

type part =
| Idea of slot
| Ranking of round

val slots : slot list

type miss =
| Not_usable
| Nobody_to_ask

type ('answer, 'why) told =
| Said of 'answer
| Missed of 'why * miss

type ('answer, 'why) asked = { came : 'answer option; missed : 'why list;
                               over : bool }

type ('idea, 'ranking, 'why) state = { first_idea : ('idea, 'why) asked;
                                      second_idea : ('idea, 'why) asked;
                                      third_idea : ('idea, 'why) asked;
                                      forwards : ('ranking, 'why) asked;
                                      backwards : ('ranking, 'why) asked }

val idea_at : ('a1, 'a2, 'a3) state -> slot -> ('a1, 'a3) asked

val ranking_at : ('a1, 'a2, 'a3) state -> round -> ('a2, 'a3) asked

type ('idea, 'ranking, 'why) news =
| Of_idea of slot * ('idea, 'why) told
| Of_ranking of round * ('ranking, 'why) told

val recorded : ('a1, 'a2, 'a3) news list list -> ('a1, 'a2, 'a3) state

val came_to : ('a1, 'a2, 'a3) state -> slot list

val rankings : ('a1, 'a2, 'a3) state -> 'a2 list

val is_ranked : ('a1, 'a2, 'a3) state -> bool

val places_all : slot list -> bool

type 'why ask = { about : part; attempt : int; again : 'why option }

type 'why next =
| Ask of 'why ask list
| Keep of slot list

val next_of : ('a2 -> slot list) -> ('a1, 'a2, 'a3) state -> 'a3 next

type standing =
| Unknown
| Gathering
| Ready of bool

type call =
| Begin_it
| Leave_it
| Ask_for_the_rest

val when_called : standing -> call

val unknown_fact : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> 'a1 option

val reading_order : (int -> int -> int) -> round -> slot list

val deal : (int -> int -> int) -> ('a1 -> bool) -> 'a1 list -> (slot * 'a1) list
