(** MCP Tool Dispatcher for Corporate Equity & Candle Macroeconomy + Statistical
    Token-Efficiency Self-Improvement Engine. *)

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

type optimization_directive =
  | Enable_lazy_tool_morphism of { schema_share_bps : int }
  | Demote_passive_memory_to_graph_tool of { memory_share_bps : int }
  | Gate_source_with_sha256_cursor of { wasted_refreshes : int }
  | Improve_prefix_cache_locality of { cache_hit_bps : int }
  | Healthy_efficiency

type efficiency_report = {
  corporation_id : string;
  keeper_id : string;
  cache_hit_bps : int;
  schema_share_bps : int;
  memory_share_bps : int;
  tokens_per_verified_goal : int option;
  directives : optimization_directive list;
}

val evaluate_token_efficiency : telemetry_sample -> efficiency_report
val efficiency_report_to_yojson : efficiency_report -> Yojson.Safe.t
