(** Double-Entry Corporate Capital & Equity Exchange in exact Zarith integers.

    Separates observational LLM compute cost from endogenous corporate capital
    so [forbidden#budget_gate] in [docs/constitution.xml] remains inviolate
    while Keepers and Corporations allocate capital, trade equity shares, escrow
    limit orders and distribute verified Goal dividends without floating-point
    rounding drift. *)

type account_id =
  | Central_mint
  | Keeper_wallet of string
  | Corp_treasury of string
  | Order_escrow of string

val account_id_to_string : account_id -> string

type order_side =
  | Bid
  | Ask

val order_side_to_string : order_side -> string

type journal_entry = {
  seq : int;
  debit : account_id;
  credit : account_id;
  amount_milli : Z.t;
  memo : string;
}

type trade_fill = {
  fill_seq : int;
  corp_id : string;
  maker_order_id : string;
  taker_order_id : string;
  buyer_id : string;
  seller_id : string;
  shares : Z.t;
  price_milli : Z.t;
}

type placement = {
  placed_seq : int;
  fills : trade_fill list;
}

type resting_order = {
  order_id : string;
  corp_id : string;
  trader_id : string;
  side : order_side;
  price_milli : Z.t;
  remaining_shares : Z.t;
  escrowed_milli : Z.t;
  placed_seq : int;
}

type corporation = {
  corp_id : string;
  quorum_bps : int;
  total_shares : Z.t;
  last_price_milli : Z.t option;
  cumulative_volume_shares : Z.t;
}

type dividend_payout = {
  holder_id : string;
  shares_held : Z.t;
  paid_milli : Z.t;
}

type error =
  | Empty_identifier of string
  | Non_positive_amount of string
  | Duplicate_corporation of string
  | Unknown_corporation of string
  | Duplicate_order_id of string
  | Unknown_order_id of string
  | Insufficient_milli of {
      account : account_id;
      required : Z.t;
      available : Z.t;
    }
  | Insufficient_shares of {
      corp_id : string;
      holder_id : string;
      required : Z.t;
      available : Z.t;
    }
  | Invalid_quorum_bps of int
  | Trial_balance_mismatch of {
      net_sum : Z.t;
    }

val error_to_string : error -> string

type t

val empty : t

val mint_to_keeper :
  keeper_id:string -> amount_milli:Z.t -> memo:string -> t -> (t, error) result

val credit_corp_treasury :
  corp_id:string -> amount_milli:Z.t -> memo:string -> t -> (t, error) result

val incorporate :
  corp_id:string ->
  ?quorum_bps:int ->
  founder_allocations:(string * Z.t) list ->
  seed_capital_from:(string * Z.t) list ->
  t ->
  (t, error) result

val place_limit_order :
  order_id:string ->
  corp_id:string ->
  trader_id:string ->
  side:order_side ->
  price_milli:Z.t ->
  shares:Z.t ->
  t ->
  (t * placement, error) result
(** The exchange assigns [placed_seq] to every accepted order, including
    one filled completely on arrival. An error does not consume a number. *)

val cancel_order : order_id:string -> t -> (t, error) result

val distribute_dividend :
  corp_id:string ->
  total_milli:Z.t ->
  memo:string ->
  t ->
  (t * dividend_payout list, error) result

val check_governance_quorum :
  corp_id:string ->
  approving_holders:string list ->
  quorum_bps:int ->
  t ->
  (bool * int, error) result

val wallet_balance_milli : keeper_id:string -> t -> Z.t
val share_balance : corp_id:string -> holder_id:string -> t -> Z.t
val get_corporation : corp_id:string -> t -> (corporation, error) result
val wallet_escrowed_milli : keeper_id:string -> t -> Z.t
val resting_orders_for : corp_id:string -> t -> resting_order list
val journal_entries : t -> journal_entry list
val verify_trial_balance : t -> (Z.t, error) result

val journal_entry_to_yojson : journal_entry -> Yojson.Safe.t
val trade_fill_to_yojson : trade_fill -> Yojson.Safe.t
val resting_order_to_yojson : resting_order -> Yojson.Safe.t
val dividend_payout_to_yojson : dividend_payout -> Yojson.Safe.t
val corporation_to_yojson : corporation -> Yojson.Safe.t
