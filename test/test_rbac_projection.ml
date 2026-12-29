open Rbac_projection

let portfolio_grants () =
  List.iter
    (fun (role, expected) ->
      let view = project_dashboard_view ~role ~exchange:Candle_exchange.empty ~corporations:[] in
      let grants = Yojson.Safe.Util.member "granted_capabilities" view |> Yojson.Safe.Util.to_list in
      let portfolio = Yojson.Safe.Util.member "own_portfolio" view in
      Alcotest.(check bool) "portfolio grant" expected
        (List.mem (`String "view_own_portfolio") grants);
      Alcotest.(check bool) "portfolio payload" expected (portfolio <> `Null))
    [ (Shareholder_observer { holder_id = "holder" }, true);
      (Corp_director { corporation_id = "corp" }, false);
      (Farm_governor, false) ]

let companies_that_differ_in_case () =
  let unwrap = function
    | Ok value -> value
    | Error error -> Alcotest.fail (Candle_exchange.error_to_string error) in
  let incorporate corp_id founder exchange =
    unwrap (Candle_exchange.incorporate ~corp_id
              ~founder_allocations:[ founder, Z.of_int 10 ] ~seed_capital_from:[] exchange) in
  let exchange =
    unwrap (Candle_exchange.mint_to_keeper ~keeper_id:"holder" ~amount_milli:(Z.of_int 1_000)
              ~memo:"grant" Candle_exchange.empty)
    |> incorporate "acme" "founder"
    |> incorporate "ACME" "holder" in
  let exchange, _fills =
    unwrap (Candle_exchange.place_limit_order ~order_id:"bid" ~corp_id:"ACME" ~trader_id:"holder"
              ~side:Candle_exchange.Bid ~price_milli:(Z.of_int 5) ~shares:(Z.of_int 2) exchange) in
  let company corporation_id =
    { corporation_id; display_name = None; ticker = corporation_id; operations = None } in
  let view =
    project_dashboard_view ~role:(Shareholder_observer { holder_id = "holder" }) ~exchange
      ~corporations:[ company "acme"; company "ACME" ] in
  let portfolio = Yojson.Safe.Util.member "own_portfolio" view in
  let column rows name =
    Yojson.Safe.Util.to_list rows
    |> List.map (fun row -> Yojson.Safe.to_string (Yojson.Safe.Util.member name row)) in
  Alcotest.(check (list string)) "best bid of each company" [ "null"; {|"5"|} ]
    (column (Yojson.Safe.Util.member "corporations" view) "best_bid_mc");
  Alcotest.(check (list string)) "shares held in each company" [ {|"0"|}; {|"10"|} ]
    (column (Yojson.Safe.Util.member "positions" portfolio) "available_shares");
  Alcotest.(check string) "the one bid is counted once" "10"
    (Yojson.Safe.Util.to_string (Yojson.Safe.Util.member "escrowed_milli" portfolio))

let observations () =
  let view operations role =
    let row =
      { corporation_id = "a"; display_name = Some "Company"; ticker = "a"; operations }
    in
    let json = project_dashboard_view ~role ~exchange:Candle_exchange.empty ~corporations:[row] in
    Yojson.Safe.Util.(json |> member "corporations" |> to_list |> List.hd |> to_assoc)
  in
  let director = Corp_director { corporation_id = "a" } in
  let empty =
    Some { active_keepers = 0; keeper_queue_depths = []; operator_audit_notes = []
         ; ssh_endpoint_uris = ["local-endpoint"] }
  in
  let unknown = view None director and zero = view empty director in
  Alcotest.(check bool) "zero requires an observation" true
    (List.assoc "active_keepers" unknown = `Null && List.assoc "active_keepers" zero = `Int 0);
  Alcotest.(check bool) "only observed emptiness" true
    (not (List.mem_assoc "keeper_queue_depths" unknown) && List.assoc "keeper_queue_depths" zero = `Assoc []);
  Alcotest.(check bool) "preserve endpoint masking" true
    (List.assoc "ssh_endpoints" zero = `List [`String "redacted-ssh-0"]
     && List.assoc "ssh_endpoints" (view empty Farm_governor) = `List [`String "local-endpoint"]);
  List.iter (fun role ->
    let row = view empty role in
    Alcotest.(check bool) "scope excludes third party details" false
      (List.exists (fun k -> List.mem_assoc k row)
         ["keeper_queue_depths"; "ssh_endpoints"; "operator_audit_notes"]))
    [ Public_spectator; Corp_director { corporation_id = "A" } ]

let () =
  Alcotest.run "rbac_projection"
    [ "dashboard", [ Alcotest.test_case "observed and unobserved operations" `Quick observations;
                     Alcotest.test_case "portfolio grants match projected fields" `Quick portfolio_grants;
                     Alcotest.test_case "companies that differ only in case keep their own prices and shares" `Quick companies_that_differ_in_case ] ]
