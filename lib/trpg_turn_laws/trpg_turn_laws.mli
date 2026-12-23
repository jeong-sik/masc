
val negb : bool -> bool

val app : 'a1 list -> 'a1 list -> 'a1 list

module Nat :
 sig
  val eqb : int -> int -> bool

  val leb : int -> int -> bool

  val ltb : int -> int -> bool
 end

val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

type 'seat member = { who : 'seat; operators : bool; down : bool }

type telling =
| Nothing_asked
| The_host_tells
| Told_badly
| The_operator_decides

type ('seat, 'decision) table = { round : int; choices : int;
                                  party : 'seat member list; whole : 
                                  bool; declared : 'seat list; closed : 
                                  bool; counted : int; next : telling;
                                  question : bool;
                                  decided : 'decision option;
                                  end_told : bool; ended : bool }

type refusal =
| Over
| Not_over
| No_scene
| Another_round
| Round_closed
| No_such_choice
| Not_at_the_table
| At_the_table_already
| Answers_its_question
| The_operator_has_a_seat
| Is_down
| Has_declared
| Says_nothing
| Next_is_asked
| The_operator_owes
| Answer_first
| Nothing_is_asked
| Nothing_was_refused
| Only_the_operator_holds_back
| Another_end

type turn =
| Takes of bool
| Refuses of refusal

type line =
| Sits_down
| Declares
| Closes_the_round
| Asks_next
| Asks_the_operator
| Answers_the_question
| Tells_the_scene
| Tells_the_end
| Refuses_the_telling
| Asks_the_decision
| Answers_the_decision
| Ends

type answer =
| Write of line list
| Refused of refusal

type taken =
| Takes_choice of int
| Holds_back of bool * bool

type ('seat, 'decision) event =
| Next_asked of int * ('seat -> bool) * 'decision option
| Scene_told of int * int
| End_told of int
| Telling_refused
| Decision_asked
| Decision_answered
| Declared of int * 'seat * int option
| Operator_asked
| Operator_answered
| Closed_by_hand_or_all
| Joined of 'seat member
| Ended of 'decision option
| Plays_nothing

type ('seat, 'decision) reading =
| Reads of ('seat, 'decision) table
| Misread of refusal

val over : ('a1, 'a2) table -> bool

val has_declared : ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> 'a1 -> bool

val member_of :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> 'a1 -> 'a1 member option

val owes : ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> 'a1 member -> bool

val seat_turn : ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> 'a1 -> turn

val turn_of : ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> 'a1 -> turn

val offered : ('a1, 'a2) table -> int -> bool

val declare :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> 'a1 -> int -> int -> turn

val waiting : ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> 'a1 list

val operator_up : ('a1, 'a2) table -> 'a1 member option

val joined : ('a1, 'a2) table -> 'a1 member -> ('a1, 'a2) table

val marked : ('a1, 'a2) table -> 'a1 -> ('a1, 'a2) table

val shut : ('a1, 'a2) table -> ('a1, 'a2) table

val with_next : ('a1, 'a2) table -> telling -> ('a1, 'a2) table

val with_question : ('a1, 'a2) table -> bool -> ('a1, 'a2) table

val falls : ('a1 -> bool) -> 'a1 member -> 'a1 member

val counts : ('a1, 'a2) table -> int -> bool

val settled :
  ('a1, 'a2) table -> ('a1 -> bool) -> 'a2 option -> ('a1, 'a2) table

val round_done : ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> bool

val goes_on : ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> line list

val declaring :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> 'a1 -> int -> int -> bool ->
  answer

val operator_takes : ('a1, 'a2) table -> bool -> int option -> taken

val operator_declaring :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> ('a1 * line list) option

val closing : ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> int -> answer

val sitting :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> 'a1 -> bool -> answer

val telling_told : ('a1, 'a2) table -> answer

val telling_failed : ('a1, 'a2) table -> answer

val deciding : ('a1, 'a2) table -> bool -> answer

val ending : ('a1, 'a2) table -> answer

val asks : line -> bool

val when_measured : bool -> line list -> line list

val opened : 'a1 member list -> ('a1, 'a2) table

val read_declaration :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) table -> 'a1 -> int option -> ('a1, 'a2)
  reading

val finished : ('a1, 'a2) table -> ('a1, 'a2) table

val read :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) table -> ('a1,
  'a2) event -> ('a1, 'a2) reading

val open_story : ('a1, 'a2) table -> 'a3 option -> 'a3 option

val open_decision : ('a1, 'a2) table -> 'a3 option -> 'a3 option

val open_question : ('a1, 'a2) table -> 'a3 option -> 'a3 option

val may_stop : ('a1, 'a2) table -> bool
