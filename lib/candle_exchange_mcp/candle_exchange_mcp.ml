let tool_names =
  [
    "masc_corp_fund_wallet";
    "masc_corp_incorporate";
    "masc_corp_order_place";
    "masc_corp_order_cancel";
    "masc_corp_dividend_distribute";
    "masc_corp_governance_check";
    "masc_corp_exchange_snapshot";
  ]

let get_assoc = function
  | `Assoc fields -> Ok fields
  | _ -> Error "tool arguments must be a JSON object"

let req_string fields key =
  match List.assoc_opt key fields with
  | Some (`String s) when String.length (String.trim s) > 0 ->
      Ok (String.trim s)
  | Some (`String _) -> Error (Printf.sprintf "field %S must not be empty" key)
  | Some _ -> Error (Printf.sprintf "field %S must be a string" key)
  | None -> Error (Printf.sprintf "missing required field %S" key)

let req_z fields key =
  match List.assoc_opt key fields with
  | Some (`Int n) -> Ok (Z.of_int n)
  | Some (`Intlit s) | Some (`String s) ->
      (try Ok (Z.of_string (String.trim s))
       with Invalid_argument _ ->
         Error (Printf.sprintf "field %S is not a valid arbitrary-precision integer" key))
  | Some _ -> Error (Printf.sprintf "field %S must be an integer or numeric string" key)
  | None -> Error (Printf.sprintf "missing required field %S" key)

let req_int fields key =
  match List.assoc_opt key fields with
  | Some (`Int n) -> Ok n
  | Some _ -> Error (Printf.sprintf "field %S must be an integer" key)
  | None -> Error (Printf.sprintf "missing required field %S" key)

let req_int64 fields key =
  match List.assoc_opt key fields with
  | Some (`Int n) -> Ok (Int64.of_int n)
  | Some (`Intlit s) | Some (`String s) ->
      (match Int64.of_string_opt (String.trim s) with
       | Some v -> Ok v
       | None -> Error (Printf.sprintf "field %S is not a valid int64" key))
  | Some _ -> Error (Printf.sprintf "field %S must be an integer" key)
  | None -> Error (Printf.sprintf "missing required field %S" key)

let parse_side fields =
  match req_string fields "side" with
  | Error _ as err -> err
  | Ok "bid" | Ok "buy" -> Ok Candle_exchange.Bid
  | Ok "ask" | Ok "sell" -> Ok Candle_exchange.Ask
  | Ok other ->
      Error (Printf.sprintf "invalid side %S (expected \"bid\" or \"ask\")" other)

let parse_votes fields =
  match List.assoc_opt "yes_votes_by_holder" fields with
  | Some (`List items) ->
      let rec loop acc = function
        | [] -> Ok (List.rev acc)
        | `String holder :: rest when String.length (String.trim holder) > 0 ->
            loop (String.trim holder :: acc) rest
        | _ :: _ -> Error "yes_votes_by_holder must contain non-empty strings"
      in
      loop [] items
  | Some _ -> Error "yes_votes_by_holder must be an array of holder IDs"
  | None -> Error "missing required field \"yes_votes_by_holder\""

let map_ex_err = function
  | Ok v -> Ok v
  | Error err -> Error (Candle_exchange.error_to_string err)

let dispatch_tool ex ~tool_name ~args =
  let ( let* ) = Result.bind in
  let* fields = get_assoc args in
  match tool_name with
  | "masc_corp_fund_wallet" ->
      let* actor_id = req_string fields "actor_id" in
      let* amount_mc = req_z fields "amount_mc" in
      let* ex' =
        map_ex_err (Candle_exchange.credit_millicandles ex ~actor_id ~amount_mc)
      in
      let avail, esc = Candle_exchange.wallet_balance ex' ~actor_id in
      Ok
        ( ex',
          `Assoc
            [
              ("ok", `Bool true);
              ("actor_id", `String actor_id);
              ("available_mc", `String (Z.to_string avail));
              ("escrowed_mc", `String (Z.to_string esc));
            ] )
  | "masc_corp_incorporate" ->
      let* symbol = req_string fields "symbol" in
      let* founder_id = req_string fields "founder_id" in
      let* initial_capital_mc = req_z fields "initial_capital_mc" in
      let* authorized_shares = req_z fields "authorized_shares" in
      let* quorum_bps = req_int fields "quorum_bps" in
      let* ex' =
        map_ex_err
          (Candle_exchange.incorporate
             ex
             ~symbol
             ~founder_id
             ~initial_capital_mc
             ~authorized_shares
             ~quorum_bps)
      in
      Ok
        ( ex',
          `Assoc
            [
              ("ok", `Bool true);
              ("symbol", `String symbol);
              ("founder_id", `String founder_id);
              ("authorized_shares", `String (Z.to_string authorized_shares));
              ("treasury_mc", `String (Z.to_string initial_capital_mc));
            ] )
  | "masc_corp_order_place" ->
      let* order_id = req_string fields "order_id" in
      let* actor_id = req_string fields "actor_id" in
      let* symbol = req_string fields "symbol" in
      let* side = parse_side fields in
      let* limit_price_mc = req_z fields "limit_price_mc" in
      let* qty = req_z fields "qty" in
      let* timestamp_seq = req_int64 fields "timestamp_seq" in
      let* ex', fills, resting =
        map_ex_err
          (Candle_exchange.place_limit_order
             ex
             ~order_id
             ~actor_id
             ~symbol
             ~side
             ~limit_price_mc
             ~qty
             ~timestamp_seq)
      in
      let resting_qty =
        match resting with
        | None -> "0"
        | Some o -> Z.to_string o.remaining_qty
      in
      Ok
        ( ex',
          `Assoc
            [
              ("ok", `Bool true);
              ("order_id", `String order_id);
              ("fills_count", `Int (List.length fills));
              ("resting_qty", `String resting_qty);
            ] )
  | "masc_corp_order_cancel" ->
      let* symbol = req_string fields "symbol" in
      let* order_id = req_string fields "order_id" in
      let* actor_id = req_string fields "actor_id" in
      let* ex' =
        map_ex_err
          (Candle_exchange.cancel_order ex ~symbol ~order_id ~actor_id)
      in
      Ok
        ( ex',
          `Assoc
            [
              ("ok", `Bool true);
              ("cancelled_order_id", `String order_id);
            ] )
  | "masc_corp_dividend_distribute" ->
      let* symbol = req_string fields "symbol" in
      let* total_payout_mc = req_z fields "total_payout_mc" in
      let* ex', receipt =
        map_ex_err
          (Candle_exchange.distribute_dividend ex ~symbol ~total_payout_mc)
      in
      Ok
        ( ex',
          `Assoc
            [
              ("ok", `Bool true);
              ("symbol", `String receipt.symbol);
              ( "total_distributed_mc",
                `String (Z.to_string receipt.total_distributed_mc) );
              ("recipient_count", `Int (List.length receipt.payouts));
            ] )
  | "masc_corp_governance_check" ->
      let* symbol = req_string fields "symbol" in
      let* yes_votes_by_holder = parse_votes fields in
      let* tally =
        map_ex_err
          (Candle_exchange.check_governance_quorum
             ex
             ~symbol
             ~yes_votes_by_holder)
      in
      Ok
        ( ex,
          `Assoc
            [
              ("ok", `Bool true);
              ("symbol", `String tally.symbol);
              ("yes_shares", `String (Z.to_string tally.yes_shares));
              ("total_shares", `String (Z.to_string tally.total_shares));
              ("achieved_bps", `Int tally.achieved_bps);
              ("required_bps", `Int tally.required_bps);
              ("passed", `Bool tally.passed);
            ] )
  | "masc_corp_exchange_snapshot" ->
      Ok (ex, Candle_exchange.to_yojson ex)
  | unknown -> Error (Printf.sprintf "unknown corporate exchange tool %S" unknown)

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

let evaluate_token_efficiency (s : telemetry_sample) : efficiency_report =
  let denom_in = max 1 s.total_input_tokens in
  let denom_bytes = max 1 s.total_prompt_bytes in
  let cache_hit_bps = (min s.cached_input_tokens s.total_input_tokens * 10000) / denom_in in
  let schema_share_bps = (s.tool_schema_bytes * 10000) / denom_bytes in
  let memory_share_bps = (s.memory_recall_bytes * 10000) / denom_bytes in
  let total_tokens = s.total_input_tokens + s.total_output_tokens in
  let tokens_per_verified_goal =
    if s.verified_goals_completed <= 0 then None
    else Some (total_tokens / s.verified_goals_completed)
  in
  let directives = [] in
  let directives =
    if schema_share_bps >= 3000 then
      Enable_lazy_tool_morphism { schema_share_bps } :: directives
    else directives
  in
  let directives =
    if memory_share_bps >= 2000 then
      Demote_passive_memory_to_graph_tool { memory_share_bps } :: directives
    else directives
  in
  let directives =
    if s.unchanged_source_refreshes >= 50 then
      Gate_source_with_sha256_cursor
        { wasted_refreshes = s.unchanged_source_refreshes }
      :: directives
    else directives
  in
  let directives =
    if s.total_input_tokens >= 10000 && cache_hit_bps < 4000 then
      Improve_prefix_cache_locality { cache_hit_bps } :: directives
    else directives
  in
  let directives =
    match List.rev directives with
    | [] -> [ Healthy_efficiency ]
    | xs -> xs
  in
  {
    corporation_id = s.corporation_id;
    keeper_id = s.keeper_id;
    cache_hit_bps;
    schema_share_bps;
    memory_share_bps;
    tokens_per_verified_goal;
    directives;
  }

let directive_to_yojson = function
  | Enable_lazy_tool_morphism { schema_share_bps } ->
      `Assoc
        [
          ("action", `String "enable_lazy_tool_morphism");
          ("schema_share_bps", `Int schema_share_bps);
        ]
  | Demote_passive_memory_to_graph_tool { memory_share_bps } ->
      `Assoc
        [
          ("action", `String "demote_passive_memory_to_graph_tool");
          ("memory_share_bps", `Int memory_share_bps);
        ]
  | Gate_source_with_sha256_cursor { wasted_refreshes } ->
      `Assoc
        [
          ("action", `String "gate_source_with_sha256_cursor");
          ("wasted_refreshes", `Int wasted_refreshes);
        ]
  | Improve_prefix_cache_locality { cache_hit_bps } ->
      `Assoc
        [
          ("action", `String "improve_prefix_cache_locality");
          ("cache_hit_bps", `Int cache_hit_bps);
        ]
  | Healthy_efficiency ->
      `Assoc [ ("action", `String "healthy_efficiency") ]

let efficiency_report_to_yojson (r : efficiency_report) : Yojson.Safe.t =
  let tpg_json =
    match r.tokens_per_verified_goal with
    | None -> `Null
    | Some n -> `Int n
  in
  `Assoc
    [
      ("corporation_id", `String r.corporation_id);
      ("keeper_id", `String r.keeper_id);
      ("cache_hit_bps", `Int r.cache_hit_bps);
      ("schema_share_bps", `Int r.schema_share_bps);
      ("memory_share_bps", `Int r.memory_share_bps);
      ("tokens_per_verified_goal", tpg_json);
      ("directives", `List (List.map directive_to_yojson r.directives));
    ]
