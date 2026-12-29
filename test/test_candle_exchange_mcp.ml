let call exchange tool_name fields =
  match Candle_exchange_mcp.dispatch_tool exchange ~tool_name ~args:(`Assoc fields) with
  | Ok result -> result
  | Error reason -> Alcotest.fail reason

let fund exchange actor amount =
  call exchange "masc_corp_fund_wallet"
    [ "actor_id", `String actor; "amount_mc", `Int amount ]

let incorporate exchange symbol quorum =
  call exchange "masc_corp_incorporate"
    [ "symbol", `String symbol; "founder_id", `String "founder";
      "initial_capital_mc", `Int 100; "authorized_shares", `Int 100;
      "quorum_bps", `Int quorum ]
  |> fst

let bid exchange actor symbol id =
  call exchange "masc_corp_order_place"
    [ "order_id", `String id; "actor_id", `String actor;
      "symbol", `String symbol; "side", `String "bid";
      "limit_price_mc", `Int 10; "qty", `Int 2 ]
  |> fst

let field key expected json =
  let actual = Yojson.Safe.Util.member key json in
  Alcotest.(check string) key (Yojson.Safe.to_string expected)
    (Yojson.Safe.to_string actual)

let wallet_escrow () =
  let exchange =
    fst (fund Candle_exchange.empty "founder" 500)
    |> fun exchange -> incorporate exchange "A" 5000
    |> fun exchange -> incorporate exchange "B" 5000
    |> fun exchange -> fst (fund exchange "buyer" 100)
    |> fun exchange -> bid exchange "buyer" "A" "bid-a"
    |> fun exchange -> bid exchange "buyer" "B" "bid-b"
    |> fun exchange -> bid exchange "founder" "A" "bid-c"
  in
  let _, wallet = fund exchange "buyer" 10 in
  field "available_mc" (`String "70") wallet;
  field "escrowed_mc" (`String "40") wallet

let incorporation_quorum () =
  let exchange = incorporate (fst (fund Candle_exchange.empty "founder" 500)) "A" 7500 in
  let votes = [ "symbol", `String "A"; "yes_votes_by_holder", `List [`String "founder"] ] in
  let _, result = call exchange "masc_corp_governance_check" votes in
  field "required_bps" (`Int 7500) result;
  field "passed" (`Bool true) result;
  let _, explicit = call exchange "masc_corp_governance_check" (("quorum_bps", `Int 6000) :: votes) in
  field "required_bps" (`Int 6000) explicit

let exchange_priority () =
  let module M = Candle_exchange_mcp in
  let seeded = fst (fund Candle_exchange.empty "founder" 500) in
  let pretend =
    [ "symbol", `String "A"; "founder_id", `String "founder";
      "initial_capital_mc", `Int 100; "authorized_shares", `Int 100;
      "quorum_bps", `Int 5000; "charter_digest", `String "charter:A" ]
  in
  Alcotest.(check bool) "unaccepted charter" true
    (Result.is_error (M.dispatch_tool seeded ~tool_name:"masc_corp_incorporate" ~args:(`Assoc pretend)));
  let exchange = incorporate seeded "A" 5000 in
  let exchange = fst (fund exchange "buyer" 100) in
  let order symbol id =
    [ "order_id", `String id; "actor_id", `String "founder";
      "symbol", `String symbol; "side", `String "ask";
      "limit_price_mc", `Int 10; "qty", `Int 2 ]
  in
  let tool_name = "masc_corp_order_place" in
  let ask = order "A" "ask-1" in
  let priority seq = `Assoc (("timestamp_seq", `Int seq) :: ask) in
  Alcotest.(check bool) "external order sequence rejected" true
    (Result.is_error (M.dispatch_tool exchange ~tool_name ~args:(priority 900)));
  Alcotest.(check bool) "corrupt journal annotation" true
    (Result.is_error (M.replay_committed exchange ~tool_name
       ~args:(`Assoc (("timestamp_seq", `String "bad") :: ask))));
  let held, receipt =
    match M.replay_committed exchange ~tool_name ~args:(priority 900) with
    | Error e -> Alcotest.fail e
    | Ok pair -> pair
  in
  field "placed_seq" (`Int 1) receipt;
  let held, next = call held tool_name (order "A" "ask-2") in
  field "placed_seq" (`Int 2) next;
  let rest, fill = call held tool_name
      [ "order_id", `String "bid-1"; "actor_id", `String "buyer";
        "symbol", `String "A"; "side", `String "bid";
        "limit_price_mc", `Int 10; "qty", `Int 2 ] in
  field "placed_seq" (`Int 3) fill;
  field "resting_qty" (`String "0") fill;
  Alcotest.(check (list string)) "first accepted at this price fills first" ["ask-2"]
    (List.map (fun (o : Candle_exchange.resting_order) -> o.order_id)
       (Candle_exchange.resting_orders_for ~corp_id:"A" rest))

let () =
  Alcotest.run "candle_exchange_mcp"
    [ "rpc", [ Alcotest.test_case "exchange order survives replay" `Quick exchange_priority;
               Alcotest.test_case "wallet reports escrow across corporations" `Quick wallet_escrow;
               Alcotest.test_case "governance defaults to incorporation quorum" `Quick incorporation_quorum ] ]
