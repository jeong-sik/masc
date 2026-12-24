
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

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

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

type 'seat sitter = { sits : 'seat; for_the_operator : bool;
                      has_names : bool; scores_fit : bool }

type says = { a_premise : bool; a_goal : bool; one_line : bool;
              a_language : bool; a_known_theme : bool }

type 'seat opening_flaw =
| Shares_a_seat of 'seat sitter
| Two_operators
| Has_no_name of 'seat sitter
| Scores_do_not_fit of 'seat sitter
| No_premise
| No_goal
| Goal_of_many_lines
| No_language
| No_such_theme

val party_flaw :
  ('a1 -> 'a1 -> bool) -> 'a1 sitter list -> 'a1 opening_flaw option

val opens :
  ('a1 -> 'a1 -> bool) -> 'a1 sitter list -> says -> 'a1 opening_flaw option

type proposal = { for_campaign : int; place : int }

type design_line =
| Proposes of proposal
| Notes_on of proposal

type design_flaw =
| Never_proposed
| For_another_campaign
| Followed_by of proposal
| Note_says_nothing
| Ruleset_is_gone
| Outside_the_ruleset

val same_proposal : proposal -> proposal -> bool

val latest_for : proposal list -> int -> proposal option

val next_proposal : proposal list -> int -> proposal

val is_latest : proposal list -> proposal -> bool

val design_read : proposal list -> design_line -> proposal list option

val note_flaw : proposal list -> int -> proposal -> bool -> design_flaw option

val opens_from :
  proposal list -> int -> proposal -> bool -> bool -> design_flaw option

val waits_for_a_design :
  bool -> proposal list -> int -> proposal option -> bool

type 'request asked = { by_name : 'request; of_round : int }

type 'request pictures = { waited_for : 'request asked list; last_round : int }

val is_ask : ('a1 -> 'a1 -> bool) -> 'a1 asked -> 'a1 asked -> bool

val ask_picture : 'a1 pictures -> int -> 'a1 asked -> 'a1 pictures option

val picture_came :
  ('a1 -> 'a1 -> bool) -> 'a1 pictures -> 'a1 asked -> 'a1 pictures option

val no_pictures : 'a1 pictures
