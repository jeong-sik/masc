
val negb : bool -> bool

val fst : ('a1 * 'a2) -> 'a1

val snd : ('a1 * 'a2) -> 'a2

val length : 'a1 list -> int

val app : 'a1 list -> 'a1 list -> 'a1 list

type comparison =
| Eq
| Lt
| Gt

val add : int -> int -> int

module Nat :
 sig
  val ltb : int -> int -> bool
 end

module Pos :
 sig
  val succ : int -> int

  val add : int -> int -> int

  val add_carry : int -> int -> int

  val pred_double : int -> int

  val mul : int -> int -> int

  val compare_cont : comparison -> int -> int -> comparison

  val compare : int -> int -> comparison

  val eqb : int -> int -> bool

  val iter_op : ('a1 -> 'a1 -> 'a1) -> int -> 'a1 -> 'a1

  val to_nat : int -> int

  val of_succ_nat : int -> int
 end

module Z :
 sig
  val double : int -> int

  val succ_double : int -> int

  val pred_double : int -> int

  val pos_sub : int -> int -> int

  val add : int -> int -> int

  val opp : int -> int

  val sub : int -> int -> int

  val mul : int -> int -> int

  val compare : int -> int -> comparison

  val leb : int -> int -> bool

  val ltb : int -> int -> bool

  val eqb : int -> int -> bool

  val max : int -> int -> int

  val min : int -> int -> int

  val to_nat : int -> int

  val of_nat : int -> int
 end

val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list

val skipn : int -> 'a1 list -> 'a1 list

val nth_error : 'a1 list -> int -> 'a1 option

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

type range = { low : int; high : int }

val holds : range -> int -> bool

val within : range -> range -> bool

type ruleset = { abilities : int list; score : range; deal_count : int;
                 deal_sides : int; dropped : int; modifiers : int list;
                 dice_count : int; dice_sides : int; hp_base : int;
                 hp_ability : int; hp_floor : int; scene_hp : range;
                 goal_track : int; danger_track : int; idle_track : int;
                 option_gain : range; option_danger : range }

val modifier : ruleset -> int -> int option

val score_of : (int * int) list -> int -> int option

val seated : ruleset -> (int * int) list -> bool

val max_hp : ruleset -> (int * int) list -> int option

val total : int list -> int

val check : ruleset -> int list -> int -> int -> (int * bool) option

val face : int -> int -> bool

val dice_fit : ruleset -> int list -> bool

val insert : int -> int list -> int list

val sort : int list -> int list

val kept : ruleset -> int list -> int

val affected : int -> int -> int -> int

val after : int -> int -> int list -> int

type offer = { offer_gain : int; offer_danger : int; offer_hp : int }

type declaration =
| Rolled of int * int * bool
| HeldBack of int

val seat_of : declaration -> int

val succeeded : int -> declaration -> bool

val failed : int -> declaration -> bool

val rolled : declaration -> bool

val rises :
  (int -> declaration -> bool) -> (offer -> int) -> offer list -> int ->
  declaration list -> int

val goal_rise : offer list -> declaration list -> int

val danger_rise : ruleset -> offer list -> declaration list -> int

val wound_of : offer list -> int -> declaration -> int list

val wounds : offer list -> int -> declaration list -> int list

val standing_after :
  offer list -> declaration list -> ((int * int) * int) list -> bool list

val finder : int -> declaration list -> int option

val picks_within : int -> declaration -> bool

val fair : ruleset -> offer list -> declaration list -> bool

type decision =
| GoalMet
| GoalMissed
| PartyDown

val by_tracks : ruleset -> int -> int -> decision option

val decided : ruleset -> bool list -> int -> int -> decision option

val covers : ruleset -> bool

val rising : int list -> bool

val steady : ruleset -> bool

val hp_named : ruleset -> bool

val floor_stands : ruleset -> bool

val scene_wounds : ruleset -> bool

val deal_reaches : ruleset -> bool

val gains_reach : ruleset -> bool

val dangers_reach : ruleset -> bool

val tracks_reach : ruleset -> bool

val kept_assumptions : ruleset -> bool list

type design = { design_goal_track : int; design_danger_track : int;
                design_idle_track : int; design_option_gain : range;
                design_option_danger : range; design_scene_hp : range }

val upright : range -> bool

val track_within : int -> int -> bool

val design_within : design -> ruleset -> bool

val apply_design : design -> ruleset -> ruleset

val sound : ruleset

val short_table : ruleset

val falling_table : ruleset

val unnamed_hp : ruleset

val low_floor : ruleset

val healing_scene : ruleset

val wide_deal : ruleset

val free_gain : ruleset

val free_danger : ruleset

val idle_free : ruleset

val goalless : ruleset

val dangerless : ruleset
