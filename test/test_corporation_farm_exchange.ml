let read_file path =
  let ic = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in_noerr ic)
    (fun () -> really_input_string ic (in_channel_length ic))

let unwrap_ok label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s failed: %s" label msg

let test_exchange_mcp_rbac_and_world_pack () =
  let ex = Candle_exchange.empty in
  let ex, _ =
    unwrap_ok
      "fund founder"
      (Candle_exchange_mcp.dispatch_tool
         ex
         ~tool_name:"masc_corp_fund_wallet"
         ~args:
           (`Assoc
              [
                ("actor_id", `String "keeper:founder");
                ("amount_mc", `String "500000");
              ]))
  in
  let ex, _ =
    unwrap_ok
      "fund investor"
      (Candle_exchange_mcp.dispatch_tool
         ex
         ~tool_name:"masc_corp_fund_wallet"
         ~args:
           (`Assoc
              [
                ("actor_id", `String "keeper:investor");
                ("amount_mc", `String "300000");
              ]))
  in
  let ex, _ =
    unwrap_ok
      "incorporate"
      (Candle_exchange_mcp.dispatch_tool
         ex
         ~tool_name:"masc_corp_incorporate"
         ~args:
           (`Assoc
              [
                ("symbol", `String "MASCX");
                ("founder_id", `String "keeper:founder");
                ("initial_capital_mc", `String "200000");
                ("authorized_shares", `String "1000");
                ("quorum_bps", `Int 5000);
              ]))
  in
  let ex, _ =
    unwrap_ok
      "founder ask 400 shares @ 500 mc"
      (Candle_exchange_mcp.dispatch_tool
         ex
         ~tool_name:"masc_corp_order_place"
         ~args:
           (`Assoc
              [
                ("order_id", `String "ord-ask-1");
                ("actor_id", `String "keeper:founder");
                ("symbol", `String "MASCX");
                ("side", `String "ask");
                ("limit_price_mc", `String "500");
                ("qty", `String "400");
                ("timestamp_seq", `Int 1);
              ]))
  in
  let ex, fill_json =
    unwrap_ok
      "investor bid 200 shares @ 550 mc"
      (Candle_exchange_mcp.dispatch_tool
         ex
         ~tool_name:"masc_corp_order_place"
         ~args:
           (`Assoc
              [
                ("order_id", `String "ord-bid-1");
                ("actor_id", `String "keeper:investor");
                ("symbol", `String "MASCX");
                ("side", `String "bid");
                ("limit_price_mc", `String "550");
                ("qty", `String "200");
                ("timestamp_seq", `Int 2);
              ]))
  in
  (match fill_json with
   | `Assoc fields ->
       Alcotest.(check (option int))
         "1 trade fill matched"
         (Some 1)
         (match List.assoc_opt "fills_count" fields with
          | Some (`Int n) -> Some n
          | Some _ | None -> None)
   | _ -> Alcotest.fail "expected order receipt");
  let corp_view : Rbac_projection.corp_runtime_view =
    {
      corporation_id = "corp-mascx";
      display_name = "MASC Autonomous Exchange Corp";
      ticker = "MASCX";
      active_keepers = 8;
      keeper_queue_depths = [ ("keeper:founder", 2); ("keeper:auditor", 0) ];
      ssh_endpoint_uris = [ "ssh://ops@builder.internal:2222" ];
      operator_audit_notes = [ "all systems nominal" ];
    }
  in
  let pub_json =
    Rbac_projection.project_dashboard_view
      ~role:Rbac_projection.Public_spectator
      ~exchange:ex
      ~corporations:[ corp_view ]
  in
  let pub_str = Yojson.Safe.to_string pub_json in
  Alcotest.(check bool)
    "Public_spectator JSON contains zero SSH URIs"
    false
    (String.contains pub_str '@');
  (match Rbac_projection.classify_dashboard_route "/api/v1/raw-checkpoint-dump" with
   | Rbac_projection.Purged_messy_surface _ -> ()
   | Rbac_projection.Canonical_v2_surface _
   | Rbac_projection.Deprecated_redirect _ ->
       Alcotest.fail "expected legacy raw-checkpoint-dump route to be purged");
  let eff_report =
    Candle_exchange_mcp.evaluate_token_efficiency
      {
        corporation_id = "corp-mascx";
        keeper_id = "keeper:founder";
        total_input_tokens = 100_000;
        cached_input_tokens = 25_000;
        total_output_tokens = 4_000;
        tool_schema_bytes = 66_271;
        memory_recall_bytes = 40_761;
        total_prompt_bytes = 152_600;
        verified_goals_completed = 2;
        unchanged_source_refreshes = 28_029;
      }
  in
  Alcotest.(check bool)
    "detects all 4 empirical inefficiency bottlenecks"
    true
    (List.length eff_report.directives >= 4);
  let charter_toml =
    read_file "../docs/examples/corporation-farm/corporation_farm.toml"
  in
  let wit_toml =
    read_file "../docs/examples/corporation-farm/dry_wit_catalog.toml"
  in
  let wit_cat =
    unwrap_ok "parse_wit_catalog_toml" (World_pack.parse_wit_catalog_toml wit_toml)
  in
  let ko_line =
    World_pack.lookup_wit
      wit_cat
      ~locale:World_pack.Locale_ko
      ~key:"coalesced_board_flood"
  in
  Alcotest.(check bool) "loaded Korean dry-wit line from TOML" true (Option.is_some ko_line);
  let bundle =
    unwrap_ok
      "export_world_bundle"
      (World_pack.export_world_bundle
         ~world_id:"mega-farm-v1"
         ~title:"MASC Mega-Corporation Farm Worldview"
         ~raw_assets:
           [
             ("config/corporation_farm.toml", World_pack.Asset_charter_toml, charter_toml);
             ("config/dry_wit_catalog.toml", World_pack.Asset_wit_catalog_toml, wit_toml);
           ])
  in
  let encoded = World_pack.encode_bundle_json bundle in
  let reimported =
    unwrap_ok "import_bundle_json" (World_pack.import_bundle_json encoded)
  in
  Alcotest.(check string)
    "bundle_sha256 verified intact across export/import"
    bundle.bundle_sha256
    reimported.bundle_sha256

let test_world_pack_import_shape () =
  let open World_pack in
  let bundle =
    unwrap_ok "export valid fixture"
      (export_world_bundle ~world_id:"demo" ~title:"Demo"
         ~raw_assets:[ ("prompt.md", Asset_prompt_markdown, "hello") ])
  in
  let reject expected invalid =
    match import_bundle_json (encode_bundle_json invalid) with
    | Ok _ -> Alcotest.fail ("expected rejection: " ^ expected)
    | Error actual -> Alcotest.(check string) "validation error" expected actual
  in
  reject "world_id must not be empty" { bundle with world_id = " " };
  reject "title must not be empty" { bundle with title = "" };
  reject "world_bundle must contain at least one externalized asset"
    { bundle with assets = [] };
  reject "duplicate logical_path \"prompt.md\" in world_bundle"
    { bundle with assets = bundle.assets @ bundle.assets }

let () =
  Alcotest.run
    "corporation_farm_exchange"
    [
      ( "exchange_rbac_world",
        [
          Alcotest.test_case
            "MCP stock exchange, RBAC projection, efficiency telemetry, worldview bundle"
            `Quick
            test_exchange_mcp_rbac_and_world_pack;
          Alcotest.test_case
            "World Pack rejects invalid import structure" `Quick test_world_pack_import_shape;
        ] );
    ]
