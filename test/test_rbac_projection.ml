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

let () =
  Alcotest.run "rbac_projection"
    [ "dashboard", [ Alcotest.test_case "portfolio grants match projected fields" `Quick portfolio_grants ] ]
