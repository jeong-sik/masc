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

let capability_equal a b =
  match (a, b) with
  | Cap_view_public_summary, Cap_view_public_summary
  | Cap_view_order_book, Cap_view_order_book
  | Cap_view_own_portfolio, Cap_view_own_portfolio
  | Cap_view_keeper_queues, Cap_view_keeper_queues
  | Cap_mutate_keeper_lifecycle, Cap_mutate_keeper_lifecycle
  | Cap_propose_dividend_or_ipo, Cap_propose_dividend_or_ipo
  | Cap_govern_constitution, Cap_govern_constitution
  | Cap_export_world_pack, Cap_export_world_pack ->
      true
  | ( ( Cap_view_public_summary | Cap_view_order_book | Cap_view_own_portfolio
      | Cap_view_keeper_queues | Cap_mutate_keeper_lifecycle
      | Cap_propose_dividend_or_ipo | Cap_govern_constitution
      | Cap_export_world_pack ),
      _ ) ->
      false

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
        Cap_view_own_portfolio;
        Cap_view_keeper_queues;
        Cap_mutate_keeper_lifecycle;
        Cap_propose_dividend_or_ipo;
        Cap_export_world_pack;
      ]
  | Farm_governor ->
      [
        Cap_view_public_summary;
        Cap_view_order_book;
        Cap_view_own_portfolio;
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
        Candle_exchange.best_bid_ask exchange ~symbol:c.ticker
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
      let avail, escrowed =
        Candle_exchange.wallet_balance exchange ~actor_id:holder_id
      in
      let holdings =
        corporations
        |> List.map (fun (c : corp_runtime_view) ->
             let sh_avail, sh_escrow =
               Candle_exchange.share_balance
                 exchange
                 ~symbol:c.ticker
                 ~actor_id:holder_id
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
          ("available_millicandles", `String (Z.to_string avail));
          ("escrowed_millicandles", `String (Z.to_string escrowed));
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
  | other -> Canonical_v2_surface other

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
