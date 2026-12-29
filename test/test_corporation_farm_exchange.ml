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
  Alcotest.(check int) "filled order carries the assigned sequence" 2
    Yojson.Safe.Util.(fill_json |> member "placed_seq" |> to_int);
  let corp_view : Rbac_projection.corp_runtime_view =
    {
      corporation_id = "corp-mascx";
      display_name = Some "MASC Autonomous Exchange Corp";
      ticker = "MASCX";
      operations = Some { active_keepers = 8;
      keeper_queue_depths = [ ("keeper:founder", 2); ("keeper:auditor", 0) ];
      ssh_endpoint_uris = [ "ssh://ops@builder.internal:2222" ];
      operator_audit_notes = [ "all systems nominal" ] };
    }
  in
  let pub_json =
    Rbac_projection.project_dashboard_view
      ~role:Rbac_projection.Public_spectator
      ~exchange:ex
      ~corporations:[ corp_view ]
  in
  let public_fields =
    Yojson.Safe.Util.(pub_json |> member "corporations" |> to_list |> List.hd |> to_assoc)
  in
  Alcotest.(check bool) "public summary includes observed count" true
    (List.assoc "active_keepers" public_fields = `Int 8);
  Alcotest.(check bool) "no operational detail in public summary" false
    (List.exists (fun name -> List.mem_assoc name public_fields)
      ["ssh_endpoints"; "keeper_queue_depths"; "operator_audit_notes"]);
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
  let open Candle_exchange_mcp in
  Alcotest.(check bool) "reported cache share" true (eff_report.cache_hit_bps = Observed 2500);
  Alcotest.(check bool) "observed schema bytes" true
    (eff_report.schema_share_bps = Observed (66_271 * 10_000 / 152_600));
  Alcotest.(check bool) "observed recall bytes" true
    (eff_report.memory_share_bps = Observed (40_761 * 10_000 / 152_600));
  Alcotest.(check bool) "refresh count" true (eff_report.unchanged_source_refreshes = Observed 28_029);
  Alcotest.(check bool) "tokens per verified Goal" true
    (eff_report.tokens_per_verified_goal = Observed (Z.of_int 52_000));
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

let test_evidence_boundaries () =
  let open Candle_exchange_mcp in
  let sample : telemetry_sample =
    { corporation_id = "A"; keeper_id = "K"; total_input_tokens = 0
    ; cached_input_tokens = 0; total_output_tokens = 0; tool_schema_bytes = 0
    ; memory_recall_bytes = 0; total_prompt_bytes = 0; verified_goals_completed = 0
    ; unchanged_source_refreshes = 0 }
  in
  let empty = evaluate_token_efficiency sample in
  Alcotest.(check bool) "no artificial denominators" true
    (empty.cache_hit_bps = No_observations && empty.schema_share_bps = No_observations
     && empty.memory_share_bps = No_observations && empty.tokens_per_verified_goal = No_observations);
  let measured =
    evaluate_token_efficiency
      { sample with total_input_tokens = max_int; total_output_tokens = max_int
                  ; cached_input_tokens = max_int; total_prompt_bytes = max_int
                  ; tool_schema_bytes = max_int; verified_goals_completed = 1 }
  in
  Alcotest.(check bool) "exact 100% with a measured zero" true
    (measured.cache_hit_bps = Observed 10_000 && measured.schema_share_bps = Observed 10_000
     && measured.memory_share_bps = Observed 0);
  Alcotest.(check bool) "goal cost does not wrap" true
    (measured.tokens_per_verified_goal = Observed (Z.add (Z.of_int max_int) (Z.of_int max_int)));
  let bad =
    evaluate_token_efficiency
      { sample with cached_input_tokens = 1; total_prompt_bytes = 4; tool_schema_bytes = 5
                  ; memory_recall_bytes = -1; total_output_tokens = -1
                  ; unchanged_source_refreshes = -1 }
  in
  Alcotest.(check bool) "contradictions are not clamped" true
    (bad.cache_hit_bps = Inconsistent && bad.schema_share_bps = Inconsistent
     && bad.memory_share_bps = Inconsistent && bad.tokens_per_verified_goal = Inconsistent
     && bad.unchanged_source_refreshes = Inconsistent)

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
          Alcotest.test_case "measurement boundaries" `Quick test_evidence_boundaries;
          Alcotest.test_case
            "World Pack rejects invalid import structure" `Quick test_world_pack_import_shape;
        ] );
    ]
