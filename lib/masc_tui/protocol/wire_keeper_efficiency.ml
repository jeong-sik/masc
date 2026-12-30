open Masc_tui_core
open Json_decode_fields
open Wire_common
open Result.Syntax

let keeper_efficiency_path = Keeper_efficiency_graphql_query.get_path

type tool_timing = {
  measured : int;
  missing : int;
  invalid : int;
  overflowed : bool;
  subtotal_ms : float option;
  rows_complete : bool;
  total_ms : float option;
}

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
  cost_subtotal_usd : float option;
  cost_complete : bool;
  raw_only_turns : int;
  manual_rows : int;
  calls : int;
  failed : int;
  deferred : int;
  tool_timing : tool_timing;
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
  tool_rows_rejected : int;
  cost_rows_rejected : int;
  cost_rows_conflicting : int;
  keepers : keeper_efficiency_row list;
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

let decode_timing ~calls (t : Keeper_efficiency_graphql_t.timing) =
  let* measured = nonnegative ~what:"toolTiming measured" t.measured in
  let* missing = nonnegative ~what:"toolTiming missing" t.missing in
  let* invalid = nonnegative ~what:"toolTiming invalid" t.invalid in
  let valid ms = Float.is_finite ms && ms >= 0. in
  let expected =
    if not t.rows_complete || t.overflowed || missing > 0 || invalid > 0 then None
    else if calls = 0 then Some 0.
    else t.subtotal_ms
  in
  if measured > calls || missing > calls - measured || invalid <> calls - measured - missing
     || (t.overflowed && measured < 2)
     || Option.is_some t.subtotal_ms <> (measured > 0 && not t.overflowed)
     || not (Option.for_all valid t.subtotal_ms)
     || not (Option.equal Float.equal expected t.total_ms)
  then Error "inconsistent Keeper tool timing"
  else
    Ok ({ measured; missing; invalid; overflowed = t.overflowed;
          subtotal_ms = t.subtotal_ms; rows_complete = t.rows_complete;
          total_ms = t.total_ms } : tool_timing)

let decode_keeper_efficiency_row ~observed_at
    (r : Keeper_efficiency_graphql_t.row) =
  let* keeper = required_text ~what:"keeperEfficiency keeper" r.keeper in
  let* turns = nonnegative ~what:"keeperEfficiency turns" r.turns in
  let* raw_only_turns = nonnegative ~what:"keeperEfficiency rawOnlyTurns" r.raw_only_turns in
  let* manual_rows = nonnegative ~what:"keeperEfficiency manualRows" r.manual_rows in
  let* () =
    if raw_only_turns > turns || (raw_only_turns > 0 && r.cost_complete)
    then Error "keeperEfficiency settlement coverage contradicts the month"
    else Ok ()
  in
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
  let cache_pair =
    if cache_paired_input_tokens > input_tokens
       || Option.exists (fun reads -> cache_paired_read_tokens > reads)
            (Observed.to_option cache_read_tokens)
    then None
    else Prompt_cache_counts.make ~input:cache_paired_input_tokens
        ~read:(Some cache_paired_read_tokens) ~write:None
  in
  let cache_hit_pct = match r.cache_hit_pct with
    | Some pct when Float.is_finite pct && pct >= 0. && pct <= 100. ->
      Option.bind cache_pair Prompt_cache_counts.percent
    | None | Some _ -> None
  in
  let* cost_subtotal_usd =
    match r.cost_subtotal_usd with
    | None when r.cost_complete -> Error "complete monthly charges require a measured amount"
    | None -> Ok None
    | Some _ when raw_only_turns = turns && manual_rows = 0 ->
      Error "no settled or manual rows for this amount"
    | Some amount ->
      Result.map Option.some (nonnegative_float ~what:"keeperEfficiency costSubtotalUsd" amount)
  in
  let* calls = nonnegative ~what:"keeperEfficiency calls" r.calls in
  let* failed = nonnegative ~what:"keeperEfficiency failed" r.failed in
  let* deferred = nonnegative ~what:"keeperEfficiency deferred" r.deferred in
  let* tool_timing = decode_timing ~calls r.tool_timing in
  Ok
    ({
       keeper;
       turns;
       input_tokens;
       cache_read_tokens;
       cache_paired_read_tokens = Option.map (fun (p : Prompt_cache_counts.t) -> p.read) cache_pair;
       cache_paired_input_tokens = Option.map (fun (p : Prompt_cache_counts.t) -> p.input) cache_pair;
       cache_creation_tokens;
       output_tokens;
       cache_hit_pct = observed_of_nullable ~observed_at cache_hit_pct;
       cost_subtotal_usd;
       cost_complete = r.cost_complete;
       raw_only_turns;
       manual_rows;
       calls;
       failed;
       deferred;
       tool_timing;
     }
      : keeper_efficiency_row)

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
  let* tool_rows_rejected = nonnegative ~what:"toolRowsRejected" m.tool_rows_rejected in
  let* cost_rows_rejected = nonnegative ~what:"costRowsRejected" m.cost_rows_rejected in
  let* cost_rows_conflicting = nonnegative ~what:"costRowsConflicting" m.cost_rows_conflicting in
  let* () =
    if cost_rows_conflicting = 1 then Error "one cost row cannot conflict by itself"
    else Ok ()
  in
  let* keepers =
    decode_list "keepers" (decode_keeper_efficiency_row ~observed_at) m.keepers
  in
  let* () =
    if cost_rows_conflicting > 0
       && not (List.exists (fun k -> not k.cost_complete && k.turns > k.raw_only_turns) keepers)
    then Error "a conflicting settlement needs a turn with incomplete spend"
    else Ok ()
  in
  (* The server answers no velocity samples: the field was never part of the
     REST month either. *)
  Ok
    ({
       month;
       window_kind = Some (efficiency_window_kind_of_wire m.window_kind);
       generated_at_unix;
       days_covered;
       tool_rows_rejected;
       cost_rows_rejected;
       cost_rows_conflicting;
       keepers;
       velocity = [];
     }
      : efficiency_month)
