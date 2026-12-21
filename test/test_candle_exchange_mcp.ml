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

let () =
  Alcotest.run "candle_exchange_mcp"
    [ "rpc", [ Alcotest.test_case "wallet reports escrow across corporations" `Quick wallet_escrow;
               Alcotest.test_case "governance defaults to incorporation quorum" `Quick incorporation_quorum ] ]
