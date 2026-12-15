(** Gateway-reported spend of one request, as a cost-ledger row carries it.

    A gateway that bills a subscription (OpenCode Go) reports what a request
    spent in its own usage object while [cost] stays [0]. A
    [Raw_observation Per_request] row keeps those values under three keys:
    {!billing_source_key}, {!list_cost_usd_key} and {!allowance_usd_key}.
    The writer in the keeper hooks and the readers (for example
    [Keeper_efficiency]) share this module, so the key names and the reading
    rule exist once.

    The fields are not part of [Cost_ledger.t] and do not enter any [cost_usd]
    sum. [billing_source] is the gateway's own label, kept as written; this
    module never decides which labels ought to carry an allowance. *)

type t =
  { billing_source : string option
  ; list_cost_usd : float option  (** Dollars at the model's list price. *)
  ; allowance_usd : float option
    (** Dollars the request counted against the gateway's usage limit. *)
  }

val billing_source_key : string
val list_cost_usd_key : string
val allowance_usd_key : string

val to_fields : t option -> (string * Yojson.Safe.t) list
(** The three keys, in a fixed order. A missing value, and [None] as a whole,
    is written as [null]. *)

val of_json : Yojson.Safe.t -> (t option, string) result
(** Reads the three keys of a row. A key that is missing or [null] is "the
    gateway did not report it", so a row written before these keys existed
    reads like a row from a provider that reports no spend. [Ok None] means
    none of the three is reported. A value of the wrong type, a negative or
    non-finite amount, or an empty label is [Error]: the writer never writes
    one, so it is a damaged row, not an absent fact. *)
