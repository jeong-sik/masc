open Masc_tui_core
open Json_decode_fields
open Wire_common
open Result.Syntax

let keeper_efficiency_path = Keeper_efficiency_graphql_query.get_path

type keeper_efficiency_row = {
  keeper : string;
  turns : int;
  input_tokens : int;
  cache_read_tokens : int Observed.t;
  cache_paired_read_tokens : int option;
  cache_paired_input_tokens : int option;
  cache_creation_tokens : int Observed.t;
  output_tokens : int;
  cache_hit_pct : float Observed.t;
  cost_usd : float;
  cost_complete : bool;
  calls : int;
  failed : int;
  deferred : int;
  tool_ms : float;
}

type fleet_efficiency = {
  turns_total : int;
  calls_per_turn : float;
  tool_s_per_turn : float;
  output_tokens_per_turn : float;
  input_tokens_per_turn : float;
  cost_usd_per_turn : float;
  cost_complete : bool;
  fleet_cache_hit_pct : float Observed.t;
}

type token_velocity_sample = {
  at_unix : float;
  input_tok_per_min : float Observed.t;
  cache_read_tok_per_min : float Observed.t;
  output_tok_per_min : float Observed.t;
}

type efficiency_window_kind =
  | Efficiency_month_mtd
  | Efficiency_month_complete

type efficiency_month = {
  month : string;
  window_kind : efficiency_window_kind option;
  generated_at_unix : float;
  days_covered : int;
  keepers : keeper_efficiency_row list;
  fleet : fleet_efficiency;
  velocity : token_velocity_sample list;
}

let nonnegative_float ~what f =
  if Float.is_finite f && f >= 0.0 then Ok f
  else Error (Printf.sprintf "%s must be a finite number, not negative" what)

(* A count the server leaves null is a count it did not observe. *)
let observed_nonnegative ~observed_at ~what = function
  | None -> Ok Observed.absent
  | Some n ->
      let* n = nonnegative ~what n in
      Ok (Observed.known ~observed_at n)

let efficiency_window_kind_of_wire :
    Keeper_efficiency_graphql_t.window_kind -> efficiency_window_kind =
  function
  | Keeper_efficiency_graphql_t.Month_mtd -> Efficiency_month_mtd
  | Keeper_efficiency_graphql_t.Month_complete -> Efficiency_month_complete

let decode_keeper_efficiency_row ~observed_at
    (r : Keeper_efficiency_graphql_t.row) =
  let* keeper = required_text ~what:"keeperEfficiency keeper" r.keeper in
  let* turns = nonnegative ~what:"keeperEfficiency turns" r.turns in
  let* input_tokens =
    nonnegative ~what:"keeperEfficiency inputTokens" r.input_tokens
  in
  let* output_tokens =
    nonnegative ~what:"keeperEfficiency outputTokens" r.output_tokens
  in
  let* cache_read_tokens =
    observed_nonnegative ~observed_at ~what:"keeperEfficiency cacheReadTokens"
      r.cache_read_tokens
  in
  let* cache_creation_tokens =
    observed_nonnegative ~observed_at
      ~what:"keeperEfficiency cacheCreationTokens" r.cache_creation_tokens
  in
  let* cache_paired_read_tokens =
    nonnegative ~what:"keeperEfficiency cachePairedReadTokens"
      r.cache_paired_read_tokens
  in
  let* cache_paired_input_tokens =
    nonnegative ~what:"keeperEfficiency cachePairedInputTokens"
      r.cache_paired_input_tokens
  in
  let* cost_usd = nonnegative_float ~what:"keeperEfficiency costUsd" r.cost_usd in
  let* calls = nonnegative ~what:"keeperEfficiency calls" r.calls in
  let* failed = nonnegative ~what:"keeperEfficiency failed" r.failed in
  let* deferred = nonnegative ~what:"keeperEfficiency deferred" r.deferred in
  let* tool_ms = nonnegative_float ~what:"keeperEfficiency toolMs" r.tool_ms in
  Ok
    ({
       keeper;
       turns;
       input_tokens;
       cache_read_tokens;
       cache_paired_read_tokens = Some cache_paired_read_tokens;
       cache_paired_input_tokens = Some cache_paired_input_tokens;
       cache_creation_tokens;
       output_tokens;
       cache_hit_pct = observed_of_nullable ~observed_at r.cache_hit_pct;
       cost_usd;
       cost_complete = r.cost_complete;
       calls;
       failed;
       deferred;
       tool_ms;
     }
      : keeper_efficiency_row)

let decode_fleet_efficiency ~observed_at (f : Keeper_efficiency_graphql_t.fleet)
    =
  let* turns_total =
    nonnegative ~what:"keeperEfficiency fleet turnsTotal" f.turns_total
  in
  let* calls_per_turn =
    nonnegative_float ~what:"keeperEfficiency fleet callsPerTurn"
      f.calls_per_turn
  in
  let* tool_s_per_turn =
    nonnegative_float ~what:"keeperEfficiency fleet toolSPerTurn"
      f.tool_s_per_turn
  in
  let* output_tokens_per_turn =
    nonnegative_float ~what:"keeperEfficiency fleet outputTokensPerTurn"
      f.output_tokens_per_turn
  in
  let* input_tokens_per_turn =
    nonnegative_float ~what:"keeperEfficiency fleet inputTokensPerTurn"
      f.input_tokens_per_turn
  in
  let* cost_usd_per_turn =
    nonnegative_float ~what:"keeperEfficiency fleet costUsdPerTurn"
      f.cost_usd_per_turn
  in
  Ok
    ({
       turns_total;
       calls_per_turn;
       tool_s_per_turn;
       output_tokens_per_turn;
       input_tokens_per_turn;
       cost_usd_per_turn;
       cost_complete = f.cost_complete;
       fleet_cache_hit_pct = observed_of_nullable ~observed_at f.cache_hit_pct;
     }
      : fleet_efficiency)

let decode_efficiency_month ~observed_at json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Keeper_efficiency_graphql_t.query_root) =
    try
      Ok
        (Keeper_efficiency_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeper efficiency GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeper efficiency GraphQL JSON error: " ^ msg)
  in
  let m = root.keeper_efficiency in
  let* month = required_text ~what:"keeperEfficiency month" m.month in
  let* generated_at_unix =
    nonnegative_float ~what:"keeperEfficiency generatedAt" m.generated_at
  in
  let* days_covered =
    nonnegative ~what:"keeperEfficiency daysCovered" m.days_covered
  in
  let* keepers =
    decode_list "keepers" (decode_keeper_efficiency_row ~observed_at) m.keepers
  in
  let* fleet = decode_fleet_efficiency ~observed_at m.fleet in
  (* The server answers no velocity samples: the field was never part of the
     REST month either. *)
  Ok
    ({
       month;
       window_kind = Some (efficiency_window_kind_of_wire m.window_kind);
       generated_at_unix;
       days_covered;
       keepers;
       fleet;
       velocity = [];
     }
      : efficiency_month)
