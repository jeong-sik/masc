type share_rounding = Candle_payout_laws.share_rounding = Largest_remainder | Down
type tie_break = Name_ascending | Name_descending
type deduction_rounding = Candle_payout_laws.rounding = Floor | Ceil
type rounding = deduction_rounding = Floor | Ceil
type distribution = {
  share_rounding : share_rounding;
  tie_break : tie_break;
  deduction_rounding : deduction_rounding;
}

(** The integer arithmetic of a payout (RFC-goal-candle-ledger 3.3, 3.4).

    Amounts are whole milli-candle. Nothing here uses floating point, because a
    float's [exp] and rounding can differ between machines and an amount must
    not. Intermediate products, weight sums and remainders are exact integers.
    Public amounts remain [int]; a result outside that range is refused, never
    wrapped. The rules of [payout] are extracted from proofs/candle_payout. *)

type error =
  | Negative_total
  | No_weight  (** No weights, or they sum to zero. *)
  | Negative_weight of string
  | Duplicate_name of string
  | Rate_out_of_range of int  (** A rate or floor outside [0, 1000]. *)
  | Negative_hours of int
  | Overflow  (** A final public amount would not fit in an [int]. *)

val error_to_string : error -> string

val overdue_hours : due:Ptime.t -> passed_at:Ptime.t -> int
(** Whole hours from [due] to [passed_at], rounded down. [0] when [passed_at] is
    not later than [due]. *)

type allocation = { keeper : string; weight : int; share_milli : int; amount_milli : int }

type payout = {
  coefficient : int;  (** In thousandths. *)
  unallocated_milli : int;  (** What rounding every share [Down] left unissued. *)
  allocations : allocation list;  (** In the order the names were given in. *)
}

val payout :
  distribution
  -> rate:int
  -> floor:int
  -> overdue_hours:int
  -> total:int
  -> (string * int) list
  -> (payout, error) result
(** What each name gets of [total] for its weight.

    The share of a name is [total * weight / sum of weights], rounded down.
    [Down] leaves the rest unissued; [Largest_remainder] gives the milli-candle
    left over one each to the names with the largest remainders, so the shares
    sum to [total] exactly. Equal remainders follow [tie_break], so the answer
    does not depend on the order the names are given in.

    [coefficient] is [max floor (1000 - rate * overdue_hours)]: [rate] is the
    thousandths taken per overdue hour and [floor] is the least that is paid.
    Both must lie in [0, 1000]. The coefficient is never above [1000], so
    finishing early never pays more. The amount of a name is
    [share * coefficient / 1000], rounded by [deduction_rounding]. *)

val exact : int -> Candle_payout_laws.z
(** The same number, as the extracted rules count. *)

val round_div : rounding:rounding -> Z.t -> Z.t -> Z.t
(** Exact integer division of a nonnegative numerator by a positive denominator,
    rounded down ([Floor]) or up ([Ceil]). *)
