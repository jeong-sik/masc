(** Commands for the corporate exchange simulation and measurements over
    an explicitly supplied sample. *)

type tool =
  | Fund_wallet
  | Incorporate
  | Order_place
  | Order_cancel
  | Dividend_distribute
  | Governance_check
  | Exchange_snapshot

val all_tools : tool list
val tool_to_string : tool -> string
val tool_of_string : string -> tool option
val is_read_only : tool -> bool

val tool_names : string list

(** Callers must authorize the actor and order ownership before dispatch.
    Governance checks without [quorum_bps] use the incorporation threshold. *)
val dispatch_tool :
  Candle_exchange.t ->
  tool_name:string ->
  args:Yojson.Safe.t ->
  (Candle_exchange.t * Yojson.Safe.t, string) result

(** Reconstruct one committed command from the journal after the caller has
    verified the record. Its position in the ledger determines priority.
    Fresh client requests enter only through {!dispatch_tool}. *)
val replay_committed :
  Candle_exchange.t ->
  tool_name:string ->
  args:Yojson.Safe.t ->
  (Candle_exchange.t * Yojson.Safe.t, string) result

type telemetry_sample = {
  corporation_id : string;
  keeper_id : string;
  total_input_tokens : int;
  cached_input_tokens : int;
  total_output_tokens : int;
  tool_schema_bytes : int;
  memory_recall_bytes : int;
  total_prompt_bytes : int;
  verified_goals_completed : int;
  unchanged_source_refreshes : int;
}

type 'a observation = Observed of 'a | No_observations | Inconsistent

type efficiency_report = {
  corporation_id : string;
  keeper_id : string;
  cache_hit_bps : int observation;
  schema_share_bps : int observation;
  memory_share_bps : int observation;
  tokens_per_verified_goal : Z.t observation;
  unchanged_source_refreshes : int observation;
}

val evaluate_token_efficiency : telemetry_sample -> efficiency_report
(** Each measurement has its own denominator. No denominator gives
    [No_observations], negative or contradictory counters give
    [Inconsistent]. Integer ratios round down. No measurement is a
    performance verdict or a command to change runtime policy. *)
