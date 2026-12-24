(** Candle ledger wire codecs. *)

val candle_ledger_path : ?limit:int -> unit -> string

(** {1 Fleet Candle Ledger (GraphQL [Query.candleLedger])} *)

type candle_ledger_state =
  | Ledger_present
  | Ledger_missing
  | Ledger_unavailable of string

(** Whether Candles are on, as [candle.toml] answers it. Whether balances decay
    is {!candle_half_life}. *)
type candle_configuration =
  | Configuration_off  (** There is no [candle.toml]. *)
  | Configuration_disabled of { reason : string }
      (** The file is there and does not read. *)
  | Configuration_enabled

type candle_half_life =
  | Half_life_off  (** Balances do not decay. *)
  | Half_life_hours of int

type candle_allocation = {
  keeper : string;
  amount_milli : int;
  weight : int;
}

type candle_payout_failure =
  | Candle_unreadable_due_date of string
  | Candle_judgment_refused

type candle_event_kind =
  | Candle_paid of {
      goal_id : string;
      total_milli : int;
      allocations : candle_allocation list;
    }
  | Candle_purchased of { keeper : string; item : string; amount_milli : int; equipped : bool }
  | Candle_granted of { keeper : string; amount_milli : int; reason : string }
  | Candle_gifted of {
      from_keeper : string;
      to_keeper : string;
      amount_milli : int;
      reason : string;
    }
  | Candle_gifted_item of {
      from_keeper : string;
      to_keeper : string;
      item : string;
    }
  | Candle_equipped of {
      keeper : string;
      slot : Keeper_portrait_item.slot;
      choice : string;
    }
  | Candle_half_life_set of candle_half_life
  | Candle_snapshot of {
      goal_id : string;
      title : string;
      linked_task_count : int;
    }
  | Candle_payout_owed of { goal_id : string }
  | Candle_candidates of {
      goal_id : string;
      observation : string;
      candidate_task_count : int;
      candidate_keeper_count : int;
    }
  | Candle_candidates_fenced of {
      goal_id : string;
      observation : string;
      candidate_task_count : int;
      candidate_keeper_count : int;
    }
  | Candle_window_held of { goal_id : string; task_count : int }
  | Candle_window_released of { goal_id : string }
  | Candle_unattributed of {
      goal_id : string;
      reason : string;
      observation : string;
      diagnostic_hint : string option;
    }
  | Candle_payout_failed of { goal_id : string; failure : candle_payout_failure }

type candle_event = {
  seq : int;
  at_unix : float;
  kind : candle_event_kind;
}

type candle_balance_row = {
  keeper : string;
  balance_milli : int;
  decayed_milli : string;
  last_event_unix : float option;
  owned_items : string list;
}

type candle_diagnostics = {
  unattributed_count : int;
  backlog_fenced_count : int;
  zero_linked_tasks_goals : int;
  held_windows_count : int;
}

type candle_ledger = {
  ledger_state : candle_ledger_state;
  total_events : int;
  balance_error : string option;
  policy_configuration : candle_configuration;
  pricing_mode : string;
  half_life : candle_half_life;
  issued_milli : string;
  burned_milli : string;
  circulating_milli : string;
  total_supply_milli : string;
  active_keepers : int;
  diagnostics : candle_diagnostics;
  balances : candle_balance_row list;
  recent_events : candle_event list;
}

type candle_ledger_read =
  | Candle_ledger_ready of candle_ledger
  | Candle_ledger_unavailable of { reason : string }

val decode_candle_ledger_read :
  Yojson.Safe.t -> (candle_ledger_read, string) result

val decode_candle_ledger : Yojson.Safe.t -> (candle_ledger, string) result
