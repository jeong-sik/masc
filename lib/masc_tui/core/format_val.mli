(** Typed compact numeric and observation formatting.

    Strictly separates present numeric values from [Unreported], [Absent],
    [Loading], and [Failed] — and explicitly distinguishes subscription zero
    (["$0 Sub"]) from exhausted credits (["$0 Exhausted"]) and unreported
    accounts (["? Unreported"]). *)

type unit_kind =
  | Count
  | Rate_per_sec
  | Percent
  | Share_percent
      (** A share from 0 to 100. Only exact endpoints display as empty or full. *)
  | Milliseconds
  | Bytes
  | Tokens
  | Usd
  | Candles

type cost_state =
  | Amount of float
  | Credit_amount of {
      remaining : float;
      total : float option;
      currency : string;
    }
  | Overage of { in_use : bool }
  | Subscription_zero
  | Exhausted_zero
  | Unreported

val canonicalize_currency : string -> string option
(** Blank labels have no currency. Normalize other provider labels (["$"] ->
    ["USD"], ["RMB"] -> ["CNY"], ["CREDIT"] -> ["CREDITS"], otherwise trimmed
    uppercase). *)

val format_credit_amount : currency:string -> float -> string
(** Format a provider credit balance honestly in its reported currency
    (["$25.00"], ["CNY 50.00"], ["2500.75 cr"], ["$<0.01"]). Non-finite values
    and missing currency labels format as ["?"]. *)

val format_milli_candles : int -> string
(** A Candle amount in exact thousandths, including the currency suffix. *)
val format_value : unit_kind -> float -> string
(** Format a finite value compactly for the given unit (e.g. ["38.7k"],
    ["1.4k/s"], ["95.7%"], ["14.2ms"], ["3.9 GiB"], ["18.8B tok"], ["$40.95"],
    ["12.400 C"]). Non-finite floats format as ["?"]. *)

val format_observed : unit_kind -> float Observed.t -> lang:Say.lang -> string
(** Format an observed float without ever collapsing [Unreported], [Absent],
    [Loading], or [Failed] into ["0"]. *)

val title_with_count : string -> int Observed.t -> string
(** [title (n)] for a list that was read, and [title] alone for one that was
    not: ["(0)"] would say the list is empty. *)

val format_cost : cost_state -> lang:Say.lang -> string
(** Format cost/credit state with explicit ["$0 Sub"] / ["$0 Exhausted"] /
    ["? Unreported"] spelling. *)

val format_delta_pct : float -> string
(** Format a percentage delta with width-1 geometric arrow (e.g. ["▲+1.2%"],
    ["▼-3.4%"], ["─0.0%"]). *)

val format_duration_s : float -> string
(** Compact human duration (e.g. ["42s"], ["1h58m"], ["3d4h"]). *)

val format_age_short : now_unix:float -> float -> string
(** Compact relative age from [ts_unix] to [now_unix]: ["now"] under 5s,
    otherwise {!format_duration_s}, or {!Glyph.Missing_absent} when invalid. *)

val format_relative_age : now_unix:float -> at_unix:float -> string option
(** {!format_duration_s} from [at_unix] to [now_unix], or no time when it is
    later; [None] when either is not a time. *)

val format_ago : now_unix:float -> float -> lang:Say.lang -> string
(** ["5m 전"] / ["5m ago"], or {!Glyph.Missing_absent} when either is not a
    time. *)

val format_due : now_unix:float -> float -> lang:Say.lang -> string
(** ["5m 뒤"] / ["in 5m"] before the time and ["5m 늦음"] / ["5m late"] after
    it, or {!Glyph.Missing_absent} when either is not a time. *)

val format_hhmm_opt : ?tz_offset_sec:int -> float -> string option
(** Format Unix seconds as ["HH:MM"] in the given UTC offset (default [0]),
    returning [None] for non-finite or non-positive timestamps. *)
