type role =
  | Public_spectator
  | Shareholder_observer of { holder_id : string }
  | Keeper_operator of { corporation_id : string }
  | Corp_director of { corporation_id : string }
  | Farm_governor

type capability =
  | Cap_view_public_summary
  | Cap_view_order_book
  | Cap_view_own_portfolio
  | Cap_view_keeper_queues
  | Cap_mutate_keeper_lifecycle
  | Cap_propose_dividend_or_ipo
  | Cap_govern_constitution
  | Cap_export_world_pack

let capability_rank = function
  | Cap_view_public_summary -> 0
  | Cap_view_order_book -> 1
  | Cap_view_own_portfolio -> 2
  | Cap_view_keeper_queues -> 3
  | Cap_mutate_keeper_lifecycle -> 4
  | Cap_propose_dividend_or_ipo -> 5
  | Cap_govern_constitution -> 6
  | Cap_export_world_pack -> 7

let capability_equal a b = Int.equal (capability_rank a) (capability_rank b)

let capabilities_of_role = function
  | Public_spectator -> [ Cap_view_public_summary ]
  | Shareholder_observer _ ->
      [
        Cap_view_public_summary;
        Cap_view_order_book;
        Cap_view_own_portfolio;
      ]
  | Keeper_operator _ ->
      [
        Cap_view_public_summary;
        Cap_view_order_book;
        Cap_view_keeper_queues;
        Cap_mutate_keeper_lifecycle;
      ]
  | Corp_director _ ->
      [
        Cap_view_public_summary;
        Cap_view_order_book;
        Cap_view_keeper_queues;
        Cap_mutate_keeper_lifecycle;
        Cap_propose_dividend_or_ipo;
        Cap_export_world_pack;
      ]
  | Farm_governor ->
      [
        Cap_view_public_summary;
        Cap_view_order_book;
        Cap_view_keeper_queues;
        Cap_mutate_keeper_lifecycle;
        Cap_propose_dividend_or_ipo;
        Cap_govern_constitution;
        Cap_export_world_pack;
      ]

let has_capability role cap =
  List.exists (capability_equal cap) (capabilities_of_role role)

let capability_to_string = function
  | Cap_view_public_summary -> "view_public_summary"
  | Cap_view_order_book -> "view_order_book"
  | Cap_view_own_portfolio -> "view_own_portfolio"
  | Cap_view_keeper_queues -> "view_keeper_queues"
  | Cap_mutate_keeper_lifecycle -> "mutate_keeper_lifecycle"
  | Cap_propose_dividend_or_ipo -> "propose_dividend_or_ipo"
  | Cap_govern_constitution -> "govern_constitution"
  | Cap_export_world_pack -> "export_world_pack"

type corp_runtime_view = {
  corporation_id : string;
  display_name : string;
  ticker : string;
  active_keepers : int;
  keeper_queue_depths : (string * int) list;
  ssh_endpoint_uris : string list;
  operator_audit_notes : string list;
}

let is_authorized_for_corp role target_corp =
  match role with
  | Public_spectator | Shareholder_observer _ -> false
  | Keeper_operator { corporation_id } | Corp_director { corporation_id } ->
      String.equal corporation_id target_corp
  | Farm_governor -> true

let can_see_raw_endpoints = function
  | Farm_governor -> true
  | Public_spectator | Shareholder_observer _ | Keeper_operator _
  | Corp_director _ ->
      false

let orders_for_corp_or_ticker exchange (c : corp_runtime_view) =
  let by_id =
    Candle_exchange.resting_orders_for ~corp_id:c.corporation_id exchange
  in
  match by_id with
  | _ :: _ -> by_id
  | [] -> Candle_exchange.resting_orders_for ~corp_id:c.ticker exchange

let compute_best_bid_ask orders =
  List.fold_left
    (fun (best_b, best_a) (o : Candle_exchange.resting_order) ->
      match o.side with
      | Candle_exchange.Bid ->
          let next_b =
            match best_b with
            | None -> Some o.price_milli
            | Some prev -> Some (Z.max prev o.price_milli)
          in
          (next_b, best_a)
      | Candle_exchange.Ask ->
          let next_a =
            match best_a with
            | None -> Some o.price_milli
            | Some prev -> Some (Z.min prev o.price_milli)
          in
          (best_b, next_a))
    (None, None)
    orders

let project_single_corp ~role ~exchange (c : corp_runtime_view) : Yojson.Safe.t =
  let base_fields =
    [
      ("corporation_id", `String c.corporation_id);
      ("display_name", `String c.display_name);
      ("ticker", `String c.ticker);
      ("active_keepers", `Int c.active_keepers);
    ]
  in
  let market_fields =
    if has_capability role Cap_view_order_book then
      let bid, ask =
        compute_best_bid_ask (orders_for_corp_or_ticker exchange c)
      in
      let z_opt = function
        | None -> `Null
        | Some z -> `String (Z.to_string z)
      in
      [
        ("best_bid_mc", z_opt bid);
        ("best_ask_mc", z_opt ask);
      ]
    else []
  in
  let ops_fields =
    if is_authorized_for_corp role c.corporation_id then
      let queues_json =
        `Assoc
          (List.map (fun (k, d) -> (k, `Int d)) c.keeper_queue_depths)
      in
      let notes_json =
        `List (List.map (fun s -> `String s) c.operator_audit_notes)
      in
      let endpoints_json =
        if can_see_raw_endpoints role then
          `List (List.map (fun u -> `String u) c.ssh_endpoint_uris)
        else
          `List
            (List.mapi
               (fun idx _ -> `String (Printf.sprintf "redacted-ssh-%d" idx))
               c.ssh_endpoint_uris)
      in
      [
        ("keeper_queue_depths", queues_json);
        ("operator_audit_notes", notes_json);
        ("ssh_endpoints", endpoints_json);
      ]
    else []
  in
  `Assoc (base_fields @ market_fields @ ops_fields)

let role_name = function
  | Public_spectator -> "public_spectator"
  | Shareholder_observer _ -> "shareholder_observer"
  | Keeper_operator _ -> "keeper_operator"
  | Corp_director _ -> "corp_director"
  | Farm_governor -> "farm_governor"

let project_portfolio ~role ~exchange (corporations : corp_runtime_view list) =
  match role with
  | Shareholder_observer { holder_id } ->
      let avail =
        Candle_exchange.wallet_balance_milli ~keeper_id:holder_id exchange
      in
      let escrowed =
        List.fold_left
          (fun acc (c : corp_runtime_view) ->
            List.fold_left
              (fun inner (o : Candle_exchange.resting_order) ->
                if String.equal o.trader_id holder_id then
                  Z.add inner o.escrowed_milli
                else inner)
              acc
              (orders_for_corp_or_ticker exchange c))
          Z.zero
          corporations
      in
      let holdings =
        corporations
        |> List.map (fun (c : corp_runtime_view) ->
             let sh_id =
               Candle_exchange.share_balance
                 ~corp_id:c.corporation_id
                 ~holder_id
                 exchange
             in
             let sh_avail =
               if Z.compare sh_id Z.zero > 0 then sh_id
               else
                 Candle_exchange.share_balance
                   ~corp_id:c.ticker
                   ~holder_id
                   exchange
             in
             let sh_escrow =
               List.fold_left
                 (fun inner (o : Candle_exchange.resting_order) ->
                   match o.side with
                   | Candle_exchange.Ask when String.equal o.trader_id holder_id ->
                       Z.add inner o.remaining_shares
                   | Candle_exchange.Bid | Candle_exchange.Ask -> inner)
                 Z.zero
                 (orders_for_corp_or_ticker exchange c)
             in
             `Assoc
               [
                 ("ticker", `String c.ticker);
                 ("available_shares", `String (Z.to_string sh_avail));
                 ("escrowed_shares", `String (Z.to_string sh_escrow));
               ])
      in
      `Assoc
        [
          ("holder_id", `String holder_id);
          ("available_milli", `String (Z.to_string avail));
          ("escrowed_milli", `String (Z.to_string escrowed));
          ("positions", `List holdings);
        ]
  | Public_spectator | Keeper_operator _ | Corp_director _ | Farm_governor ->
      `Null

let project_dashboard_view ~role ~exchange ~corporations =
  let grants =
    capabilities_of_role role
    |> List.map (fun c -> `String (capability_to_string c))
  in
  `Assoc
    [
      ("principal_role", `String (role_name role));
      ("granted_capabilities", `List grants);
      ("own_portfolio", project_portfolio ~role ~exchange corporations);
      ( "corporations",
        `List (List.map (project_single_corp ~role ~exchange) corporations) );
    ]

type route_disposition =
  | Canonical_v2_surface of string
  | Deprecated_redirect of {
      legacy_path : string;
      canonical_path : string;
      sunset_note : string;
    }
  | Purged_messy_surface of {
      legacy_path : string;
      reason : string;
    }

let classify_dashboard_route raw_path =
  let path = String.trim raw_path in
  match path with
  | "/dashboard/v2/farm"
  | "/dashboard/v2/exchange"
  | "/dashboard/v2/keepers"
  | "/dashboard/v2/graph"
  | "/dashboard/v2/telemetry" ->
      Canonical_v2_surface path
  | "/dashboard/legacy-poll" | "/api/v1/raw-checkpoint-dump" ->
      Purged_messy_surface
        {
          legacy_path = path;
          reason =
            "removed unpaginated full-checkpoint/polling endpoint; subscribe to SSE + O(1) head summary";
        }
  | "/dashboard/debug-tokens-unscoped" ->
      Purged_messy_surface
        {
          legacy_path = path;
          reason =
            "removed unscoped debug surface that mixed operator secrets with public spectator HTML";
        }
  | "/dashboard/candle-shop-v0" ->
      Deprecated_redirect
        {
          legacy_path = path;
          canonical_path = "/dashboard/v2/exchange";
          sunset_note =
            "cosmetic-only v0 candle view superseded by Two-Ledger Corporate & Equity Exchange";
        }
  | "/dashboard/agents" ->
      Deprecated_redirect
        {
          legacy_path = path;
          canonical_path = "/dashboard/v2/keepers";
          sunset_note =
            "flat agent list superseded by Corporation x Salience-Queue Keeper matrix";
        }
  | other ->
      Purged_messy_surface { legacy_path = other; reason = "unrecognized dashboard route" }

let route_disposition_to_yojson = function
  | Canonical_v2_surface p ->
      `Assoc [ ("status", `String "canonical_v2"); ("path", `String p) ]
  | Deprecated_redirect { legacy_path; canonical_path; sunset_note } ->
      `Assoc
        [
          ("status", `String "deprecated_redirect");
          ("legacy_path", `String legacy_path);
          ("canonical_path", `String canonical_path);
          ("sunset_note", `String sunset_note);
        ]
  | Purged_messy_surface { legacy_path; reason } ->
      `Assoc
        [
          ("status", `String "purged");
          ("legacy_path", `String legacy_path);
          ("reason", `String reason);
        ]
