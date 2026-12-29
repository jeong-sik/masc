type tool =
  | Fund_wallet
  | Incorporate
  | Order_place
  | Order_cancel
  | Dividend_distribute
  | Governance_check
  | Exchange_snapshot

let all_tools =
  [
    Fund_wallet;
    Incorporate;
    Order_place;
    Order_cancel;
    Dividend_distribute;
    Governance_check;
    Exchange_snapshot;
  ]

let tool_to_string = function
  | Fund_wallet -> "masc_corp_fund_wallet"
  | Incorporate -> "masc_corp_incorporate"
  | Order_place -> "masc_corp_order_place"
  | Order_cancel -> "masc_corp_order_cancel"
  | Dividend_distribute -> "masc_corp_dividend_distribute"
  | Governance_check -> "masc_corp_governance_check"
  | Exchange_snapshot -> "masc_corp_exchange_snapshot"

let tool_of_string name =
  List.find_opt (fun t -> String.equal (tool_to_string t) name) all_tools

let is_read_only = function
  | Governance_check | Exchange_snapshot -> true
  | Fund_wallet | Incorporate | Order_place | Order_cancel | Dividend_distribute ->
      false

let tool_names = List.map tool_to_string all_tools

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

let opt_int fields key ~default =
  match List.assoc_opt key fields with
  | Some (`Int n) -> Ok n
  | Some `Null | None -> Ok default
  | Some _ -> Error (Printf.sprintf "field %S must be an integer" key)

let parse_side fields =
  match req_string fields "side" with
  | Error _ as err -> err
  | Ok ("bid" | "buy") -> Ok Candle_exchange.Bid
  | Ok ("ask" | "sell") -> Ok Candle_exchange.Ask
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

let escrowed_milli_for_actor ex ~corp_id ~actor_id =
  Candle_exchange.resting_orders_for ~corp_id ex
  |> List.fold_left
       (fun acc (o : Candle_exchange.resting_order) ->
         if String.equal o.trader_id actor_id then Z.add acc o.escrowed_milli
         else acc)
       Z.zero

let apply_command ex ~tool_name fields =
  let open Result.Syntax in
  match tool_of_string tool_name with
  | Some Fund_wallet ->
      let* actor_id = req_string fields "actor_id" in
      let* amount_mc = req_z fields "amount_mc" in
      let* ex' =
        map_ex_err
          (Candle_exchange.mint_to_keeper
             ~keeper_id:actor_id
             ~amount_milli:amount_mc
             ~memo:"mcp:fund_wallet"
             ex)
      in
      let avail = Candle_exchange.wallet_balance_milli ~keeper_id:actor_id ex' in
      let escrow = Candle_exchange.wallet_escrowed_milli ~keeper_id:actor_id ex' in
      Ok
        ( ex',
          `Assoc
            [
              ("ok", `Bool true);
              ("actor_id", `String actor_id);
              ("available_mc", `String (Z.to_string avail));
              ("escrowed_mc", `String (Z.to_string escrow));
            ] )
  | Some Incorporate ->
      let* symbol = req_string fields "symbol" in
      let* founder_id = req_string fields "founder_id" in
      let* initial_capital_mc = req_z fields "initial_capital_mc" in
      let* authorized_shares = req_z fields "authorized_shares" in
      let* quorum_bps = req_int fields "quorum_bps" in
      if quorum_bps < 1 || quorum_bps > 10_000 then
        Error (Printf.sprintf "quorum_bps %d must lie in 1..10000" quorum_bps)
      else
        let* ex' =
          map_ex_err
            (Candle_exchange.incorporate
               ~corp_id:symbol
               ~quorum_bps
               ~founder_allocations:[ (founder_id, authorized_shares) ]
               ~seed_capital_from:[ (founder_id, initial_capital_mc) ]
               ex)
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
                ("quorum_bps", `Int quorum_bps);
              ] )
  | Some Order_place ->
      let* order_id = req_string fields "order_id" in
      let* actor_id = req_string fields "actor_id" in
      let* symbol = req_string fields "symbol" in
      let* side = parse_side fields in
      let* limit_price_mc = req_z fields "limit_price_mc" in
      let* qty = req_z fields "qty" in
      let* ex', placement =
        map_ex_err
          (Candle_exchange.place_limit_order
             ~order_id
             ~corp_id:symbol
             ~trader_id:actor_id
             ~side
             ~price_milli:limit_price_mc
             ~shares:qty
             ex)
      in
      let resting_qty =
        match
          List.find_opt
            (fun (o : Candle_exchange.resting_order) ->
              String.equal o.order_id order_id)
            (Candle_exchange.resting_orders_for ~corp_id:symbol ex')
        with
        | None -> "0"
        | Some o -> Z.to_string o.remaining_shares
      in
      let escrowed_mc = escrowed_milli_for_actor ex' ~corp_id:symbol ~actor_id in
      Ok
        ( ex',
          `Assoc
            [
              ("ok", `Bool true);
              ("order_id", `String order_id);
              ("placed_seq", `Int placement.placed_seq);
              ("fills_count", `Int (List.length placement.fills));
              ("resting_qty", `String resting_qty);
              ("actor_escrowed_mc", `String (Z.to_string escrowed_mc));
            ] )
  | Some Order_cancel ->
      let* order_id = req_string fields "order_id" in
      let* ex' = map_ex_err (Candle_exchange.cancel_order ~order_id ex) in
      Ok
        ( ex',
          `Assoc
            [
              ("ok", `Bool true);
              ("cancelled_order_id", `String order_id);
            ] )
  | Some Dividend_distribute ->
      let* symbol = req_string fields "symbol" in
      let* total_payout_mc = req_z fields "total_payout_mc" in
      let* ex', payouts =
        map_ex_err
          (Candle_exchange.distribute_dividend
             ~corp_id:symbol
             ~total_milli:total_payout_mc
             ~memo:("mcp:dividend:" ^ symbol)
             ex)
      in
      let distributed =
        List.fold_left
          (fun acc (p : Candle_exchange.dividend_payout) ->
            Z.add acc p.paid_milli)
          Z.zero
          payouts
      in
      Ok
        ( ex',
          `Assoc
            [
              ("ok", `Bool true);
              ("symbol", `String symbol);
              ("total_distributed_mc", `String (Z.to_string distributed));
              ("recipient_count", `Int (List.length payouts));
            ] )
  | Some Governance_check ->
      let* symbol = req_string fields "symbol" in
      let* yes_votes_by_holder = parse_votes fields in
      let* corp = map_ex_err (Candle_exchange.get_corporation ~corp_id:symbol ex) in
      let* quorum_bps = opt_int fields "quorum_bps" ~default:corp.quorum_bps in
      let* passed, achieved_bps =
        map_ex_err
          (Candle_exchange.check_governance_quorum
             ~corp_id:symbol
             ~approving_holders:yes_votes_by_holder
             ~quorum_bps
             ex)
      in
      Ok
        ( ex,
          `Assoc
            [
              ("ok", `Bool true);
              ("symbol", `String symbol);
              ("achieved_bps", `Int achieved_bps);
              ("required_bps", `Int quorum_bps);
              ("passed", `Bool passed);
            ] )
  | Some Exchange_snapshot ->
      let* circulating = map_ex_err (Candle_exchange.verify_trial_balance ex) in
      let entries =
        Candle_exchange.journal_entries ex
        |> List.map Candle_exchange.journal_entry_to_yojson
      in
      Ok
        ( ex,
          `Assoc
            [
              ("ok", `Bool true);
              ("circulating_milli", `String (Z.to_string circulating));
              ("journal_count", `Int (List.length entries));
              ("journal", `List entries);
            ] )
  | None -> Error (Printf.sprintf "unknown corporate exchange tool %S" tool_name)

let replay_committed ex ~tool_name ~args =
  let open Result.Syntax in
  let* fields = get_assoc args in
  (* Order annotations in a verified journal must still be well formed.
     They cannot supply the exchange's sequence number. *)
  match tool_of_string tool_name, List.assoc_opt "timestamp_seq" fields with
  | Some Order_place, Some (`Bool _ | `Intlit _ | `String _ | `Float _ | `List _ | `Assoc _) ->
    Error "invalid order annotation in committed record"
  | (Some (Fund_wallet | Incorporate | Order_place | Order_cancel
          | Dividend_distribute | Governance_check | Exchange_snapshot) | None), _ ->
    apply_command ex ~tool_name fields

(* The ledger already has its order. New callers cannot override it or
   attach a claim about a charter that the simulation never reads. *)
let dispatch_tool ex ~tool_name ~args =
  let open Result.Syntax in
  let* fields = get_assoc args in
  match tool_of_string tool_name with
  | Some Order_place when List.mem_assoc "timestamp_seq" fields || List.mem_assoc "placed_seq" fields ->
    Error "order priority belongs to the exchange, omit timestamp_seq and placed_seq"
  | Some Incorporate when List.mem_assoc "charter_digest" fields || List.mem_assoc "charter" fields ->
    Error "incorporation does not accept a charter or charter_digest"
  | None | Some (Fund_wallet | Incorporate | Order_place | Order_cancel
                | Dividend_distribute | Governance_check | Exchange_snapshot) ->
    apply_command ex ~tool_name fields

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

let share_bps part whole =
  if whole < 0 || part < 0 || part > whole then Inconsistent
  else if whole = 0 then No_observations
  else
    let scaled = Z.mul (Z.of_int part) (Z.of_int 10_000) in
    Observed (Z.to_int (Z.div scaled (Z.of_int whole)))

let evaluate_token_efficiency (s : telemetry_sample) : efficiency_report =
  let tokens_per_verified_goal =
    if s.verified_goals_completed < 0 || s.total_input_tokens < 0 || s.total_output_tokens < 0
    then Inconsistent
    else if s.verified_goals_completed = 0 then No_observations
    else
      let total = Z.add (Z.of_int s.total_input_tokens) (Z.of_int s.total_output_tokens) in
      Observed (Z.div total (Z.of_int s.verified_goals_completed))
  in
  { corporation_id = s.corporation_id
  ; keeper_id = s.keeper_id
  ; cache_hit_bps = share_bps s.cached_input_tokens s.total_input_tokens
  ; schema_share_bps = share_bps s.tool_schema_bytes s.total_prompt_bytes
  ; memory_share_bps = share_bps s.memory_recall_bytes s.total_prompt_bytes
  ; tokens_per_verified_goal
  ; unchanged_source_refreshes =
      (if s.unchanged_source_refreshes < 0 then Inconsistent else Observed s.unchanged_source_refreshes)
  }

