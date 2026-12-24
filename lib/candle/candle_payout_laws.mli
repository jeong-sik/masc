
val negb : bool -> bool

val fst : ('a1 * 'a2) -> 'a1

val snd : ('a1 * 'a2) -> 'a2

type comparison =
| Eq
| Lt
| Gt

val compOpp : comparison -> comparison

val pred : int -> int

val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

val combine : 'a1 list -> 'a2 list -> ('a1 * 'a2) list

type positive =
| XI of positive
| XO of positive
| XH

type z =
| Z0
| Zpos of positive
| Zneg of positive

module Pos :
 sig
  val succ : positive -> positive

  val add : positive -> positive -> positive

  val add_carry : positive -> positive -> positive

  val pred_double : positive -> positive

  val mul : positive -> positive -> positive

  val compare_cont : comparison -> positive -> positive -> comparison

  val compare : positive -> positive -> comparison

  val eqb : positive -> positive -> bool
 end

module Z :
 sig
  val double : z -> z

  val succ_double : z -> z

  val pred_double : z -> z

  val pos_sub : positive -> positive -> z

  val add : z -> z -> z

  val opp : z -> z

  val sub : z -> z -> z

  val mul : z -> z -> z

  val compare : z -> z -> comparison

  val leb : z -> z -> bool

  val ltb : z -> z -> bool

  val eqb : z -> z -> bool

  val max : z -> z -> z

  val pos_div_eucl : positive -> z -> z * z

  val div_eucl : z -> z -> z * z

  val div : z -> z -> z

  val modulo : z -> z -> z
 end

val named_by : (int -> 'a1) -> 'a1 list -> int -> 'a1 list

type ('answer, 'refusal, 'loss, 'delay) kept =
| Answered of 'answer
| Refused of 'refusal
| Lost of 'loss
| Unanswered of 'delay

type slot =
| Refused_it
| Failed_otherwise

val without_an_answer : slot list -> 'a2 -> 'a3 -> ('a1, 'a2, 'a3, 'a4) kept

type wake =
| Event
| Pulse

val judge :
  (int -> (('a1, 'a2, 'a3, 'a4) kept -> 'a5) -> 'a5) -> (bool -> ('a1, 'a2,
  'a3, 'a4) kept -> 'a5) -> wake -> int -> 'a5

type next_call =
| Call of wake
| Wait_for_an_event

type left_owed =
| Nothing_new
| Asked_again
| Rejected

val woken : wake -> next_call -> next_call

val after_call : wake -> left_owed -> bool -> next_call

type ('owed, 'name, 'reason) row =
| Owed of 'owed
| Ended of 'name
| Given_up of 'name * 'reason

type ('owed, 'reason) payout =
| No_obligation
| Waiting of 'owed
| Failed of 'owed * 'reason
| Settled

val settled : ('a1, 'a2, 'a3) row list -> bool

val last_owed : ('a1, 'a2, 'a3) row list -> 'a1 option

val failure :
  ('a2 -> 'a2 -> bool) -> 'a2 -> ('a1, 'a2, 'a3) row list -> 'a3 option

val stands :
  ('a1 -> 'a2) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2, 'a3) row list -> ('a1,
  'a3) payout

val may_owe :
  ('a1 -> 'a2) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2, 'a3) row list -> 'a2 ->
  bool

val closes :
  ('a1 -> 'a2) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2, 'a3) row list -> 'a2 ->
  'a1 option

val thousand : z

val deduction_coefficient : z -> z -> z -> z

type rounding =
| Floor
| Ceil

val deduct : rounding -> z -> z -> z

type share_rounding =
| Largest_remainder
| Down

val sum : z list -> z

val total_of : ('a1 * z) list -> z

val each : (z -> z) -> ('a1 * z) list -> ('a1 * z) list

val served_first : ('a1 -> 'a1 -> bool) -> ('a1 * z) -> ('a1 * z) -> bool

val enter :
  ('a1 -> 'a1 -> bool) -> ('a1 * z) -> ('a1 * z) list -> ('a1 * z) list

val line_up : ('a1 -> 'a1 -> bool) -> ('a1 * z) list -> ('a1 * z) list

val serve : z -> ('a1 * z) list -> 'a1 list

val one_more :
  ('a1 -> 'a1 -> bool) -> 'a1 list -> ('a1 * z) list -> ('a1 * z) list

val split :
  ('a1 -> 'a1 -> bool) -> ('a1 -> 'a1 -> bool) -> share_rounding -> z ->
  ('a1 * z) list -> ('a1 * z) list

type 'name allocation = { keeper : 'name; weight : z; share : z; amount : z }

type 'name receipt = { share_rule : share_rounding; deduction_floor : 
                       z; coefficient : z; total : z; unallocated : z;
                       allocations : 'name allocation list }

type flaw =
| Coefficient_outside_its_range
| Unallocated_outside_the_total
| Unallocated_after_a_full_split
| Share_below_zero
| Amount_outside_its_share
| Share_without_a_weight
| Shares_do_not_add_up

val within : z -> z -> z -> bool

val allocation_flaw : 'a1 allocation -> flaw option

val first_flaw : 'a1 allocation list -> flaw option

val receipt_flaw : 'a1 receipt -> flaw option

val worked_out :
  ('a1 -> 'a1 -> bool) -> ('a1 -> 'a1 -> bool) -> share_rounding -> rounding
  -> z -> z -> z -> z -> ('a1 * z) list -> 'a1 receipt
