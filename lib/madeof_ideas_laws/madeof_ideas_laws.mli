
val negb : bool -> bool

val length : 'a1 list -> int

val app : 'a1 list -> 'a1 list -> 'a1 list

val add : int -> int -> int

val sub : int -> int -> int

module Nat :
 sig
  val eqb : int -> int -> bool

  val leb : int -> int -> bool

  val ltb : int -> int -> bool
 end

val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list

val firstn : int -> 'a1 list -> 'a1 list

val hd_error : 'a1 list -> 'a1 option

val rev : 'a1 list -> 'a1 list

val fold_left : ('a1 -> 'a2 -> 'a1) -> 'a2 list -> 'a1 -> 'a1

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

val combine : 'a1 list -> 'a2 list -> ('a1 * 'a2) list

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

val same_slot : slot -> slot -> bool

type miss =
| Not_usable
| Nobody_to_ask

type ('answer, 'why) told =
| Said of 'answer
| Missed of 'why * miss

type ('answer, 'why) asked = { came : 'answer option; missed : 'why list;
                               over : bool }

val unasked : ('a1, 'a2) asked

val tries : int

val heard : ('a1, 'a2) told -> ('a1, 'a2) asked -> ('a1, 'a2) asked

val reopened : ('a1, 'a2) asked -> ('a1, 'a2) asked

val has_come : ('a1, 'a2) asked -> bool

type ('idea, 'ranking, 'why) state = { first_idea : ('idea, 'why) asked;
                                      second_idea : ('idea, 'why) asked;
                                      third_idea : ('idea, 'why) asked;
                                      forwards : ('ranking, 'why) asked;
                                      backwards : ('ranking, 'why) asked }

val begun : ('a1, 'a2, 'a3) state

val idea_at : ('a1, 'a2, 'a3) state -> slot -> ('a1, 'a3) asked

val ranking_at : ('a1, 'a2, 'a3) state -> round -> ('a2, 'a3) asked

type ('idea, 'ranking, 'why) news =
| Of_idea of slot * ('idea, 'why) told
| Of_ranking of round * ('ranking, 'why) told

val hear :
  ('a1, 'a2, 'a3) state -> ('a1, 'a2, 'a3) news -> ('a1, 'a2, 'a3) state

val reopen : ('a1, 'a2, 'a3) state -> ('a1, 'a2, 'a3) state

val recorded : ('a1, 'a2, 'a3) news list list -> ('a1, 'a2, 'a3) state

val came_to : ('a1, 'a2, 'a3) state -> slot list

val given_by : ('a1, 'a2) asked -> 'a1 list

val rankings : ('a1, 'a2, 'a3) state -> 'a2 list

val is_ranked : ('a1, 'a2, 'a3) state -> bool

val places_all : slot list -> bool

val place : slot -> slot list -> int

val places : slot -> slot list list -> int

val stands_before : slot list -> slot list list -> slot -> slot -> bool

val insert : (slot -> slot -> bool) -> slot -> slot list -> slot list

val best_first : (slot -> slot -> bool) -> slot list -> slot list

val most_kept : int

val highest : ('a2 -> slot list) -> ('a1, 'a2, 'a3) state -> slot list

type 'why ask = { about : part; attempt : int; again : 'why option }

val asks_of : part -> ('a1, 'a2) asked -> 'a2 ask list

val idea_asks : ('a1, 'a2, 'a3) state -> 'a3 ask list

val ranking_asks : ('a1, 'a2, 'a3) state -> 'a3 ask list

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

val pull : int -> 'a1 -> 'a1 list -> 'a1 * 'a1 list

val draw : (int -> int -> int) -> int -> int -> 'a1 list -> 'a1 list

val reading_order : (int -> int -> int) -> round -> slot list

val hand : (int -> int -> int) -> ('a1 -> bool) -> 'a1 list -> 'a1 list

val deal :
  (int -> int -> int) -> ('a1 -> bool) -> 'a1 list -> (slot * 'a1) list
