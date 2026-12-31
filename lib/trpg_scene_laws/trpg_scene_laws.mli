
val negb : bool -> bool

val length : 'a1 list -> int

val app : 'a1 list -> 'a1 list -> 'a1 list

module Nat :
 sig
  val eqb : int -> int -> bool

  val leb : int -> int -> bool

  val ltb : int -> int -> bool
 end

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

type 'choice scene_flaw =
| Too_few_or_too_many
| Rolls_no_ability of 'choice
| Difficulty_outside of 'choice
| Stakes_outside of 'choice
| All_roll_one_ability
| Two_are_alike

val choice_flaw :
  ('a1 -> int option) -> ('a1 -> bool) -> ('a1 -> bool) -> 'a1 -> 'a1
  scene_flaw option

val first_flaw :
  ('a1 -> int option) -> ('a1 -> bool) -> ('a1 -> bool) -> 'a1 list -> 'a1
  scene_flaw option

val other_ability : ('a1 -> int option) -> 'a1 -> 'a1 -> bool

val two_abilities : ('a1 -> int option) -> 'a1 list -> bool

val some_alike : ('a1 -> 'a1 -> bool) -> 'a1 list -> bool

val flaw_of :
  ('a1 -> int option) -> ('a1 -> bool) -> ('a1 -> bool) -> ('a1 -> 'a1 ->
  bool) -> int -> int -> 'a1 list -> 'a1 scene_flaw option

val can_be_told : int -> bool

type 'seat sitter = { sits : 'seat; for_the_operator : bool; has_names : 
                      bool; scores_fit : bool }

type says = { a_premise : bool; a_goal : bool; one_line : bool;
              a_language : bool; a_known_theme : bool }

type 'seat opening_flaw =
| Nobody_sits
| Too_many_sit
| Shares_a_seat of 'seat sitter
| Two_operators
| Has_no_name of 'seat sitter
| Scores_do_not_fit of 'seat sitter
| No_premise
| No_goal
| Goal_of_many_lines
| No_language
| No_such_theme

val asked_as_seats : 'a1 sitter list -> int

val party_flaw :
  ('a1 -> 'a1 -> bool) -> 'a1 sitter list -> 'a1 opening_flaw option

val seating_flaw :
  ('a1 -> 'a1 -> bool) -> int -> 'a1 sitter list -> 'a1 opening_flaw option

val opens :
  ('a1 -> 'a1 -> bool) -> int -> 'a1 sitter list -> says -> 'a1 opening_flaw
  option

type 'request asked = { by_name : 'request; of_round : int }

type 'request pictures = { waited_for : 'request asked list; last_round : int }

val is_ask : ('a1 -> 'a1 -> bool) -> 'a1 asked -> 'a1 asked -> bool

val ask_picture : 'a1 pictures -> int -> 'a1 asked -> 'a1 pictures option

val picture_came :
  ('a1 -> 'a1 -> bool) -> 'a1 pictures -> 'a1 asked -> 'a1 pictures option

val no_pictures : 'a1 pictures
