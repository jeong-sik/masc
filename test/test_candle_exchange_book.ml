let unwrap_ok to_err = function
  | Ok v -> v
  | Error e -> Alcotest.fail (to_err e)
;;

let test_candle_exchange_cda_dividend_and_trial_balance () =
  let unwrap x = unwrap_ok Candle_exchange.error_to_string x in
  let ex = Candle_exchange.empty in
  let ex =
    unwrap
      (Candle_exchange.mint_to_keeper
         ~keeper_id:"alice"
         ~amount_milli:(Z.of_int 100_000)
         ~memo:"genesis_grant"
         ex)
  in
  let ex =
    unwrap
      (Candle_exchange.mint_to_keeper
         ~keeper_id:"bob"
         ~amount_milli:(Z.of_int 100_000)
         ~memo:"genesis_grant"
         ex)
  in
  let ex =
    unwrap
      (Candle_exchange.mint_to_keeper
         ~keeper_id:"carol"
         ~amount_milli:(Z.of_int 50_000)
         ~memo:"genesis_grant"
         ex)
  in
  let ex =
    unwrap
      (Candle_exchange.incorporate
         ~corp_id:"corp-kernel"
         ~founder_allocations:[ "alice", Z.of_int 60; "bob", Z.of_int 40 ]
         ~seed_capital_from:[ "alice", Z.of_int 30_000; "bob", Z.of_int 20_000 ]
         ex)
  in
  let ex, first =
    unwrap
      (Candle_exchange.place_limit_order
         ~order_id:"ask-1"
         ~corp_id:"corp-kernel"
         ~trader_id:"alice"
         ~side:Candle_exchange.Ask
         ~price_milli:(Z.of_int 1_200)
         ~shares:(Z.of_int 10)
         ex)
  in
  Alcotest.check Alcotest.int "first accepted order" 1 first.placed_seq;
  Alcotest.check Alcotest.int "resting ask does not self-fill" 0 (List.length first.fills);
  let ex, second =
    unwrap
      (Candle_exchange.place_limit_order
         ~order_id:"bid-1"
         ~corp_id:"corp-kernel"
         ~trader_id:"carol"
         ~side:Candle_exchange.Bid
         ~price_milli:(Z.of_int 1_500)
         ~shares:(Z.of_int 15)
         ex)
  in
  Alcotest.check Alcotest.int "second accepted order" 2 second.placed_seq;
  Alcotest.check Alcotest.int "one fill executed" 1 (List.length second.fills);
  let fill_json = Candle_exchange.trade_fill_to_yojson (List.hd second.fills) in
  let text key json = Yojson.Safe.Util.(json |> member key |> to_string) in
  Alcotest.(check string) "resting order is maker" "ask-1" (text "maker_order_id" fill_json);
  Alcotest.(check string) "incoming order is taker" "bid-1" (text "taker_order_id" fill_json);
  Alcotest.(check string) "matched at maker price" "1200" (text "price_milli" fill_json);
  let resting = Candle_exchange.resting_orders_for ~corp_id:"corp-kernel" ex in
  Alcotest.check Alcotest.int "one partial bid rests" 1 (List.length resting);
  let resting_json = Candle_exchange.resting_order_to_yojson (List.hd resting) in
  Alcotest.(check string) "unfilled shares" "5" (text "remaining_shares" resting_json);
  Alcotest.(check int) "resting and incoming sequence agree" second.placed_seq
    Yojson.Safe.Util.(resting_json |> member "placed_seq" |> to_int);
  Alcotest.check
    Alcotest.string
    "carol wallet reflects 12,000 spent + 7,500 still escrowed = 30,500 left"
    "30500"
    (Z.to_string (Candle_exchange.wallet_balance_milli ~keeper_id:"carol" ex));
  Alcotest.check
    Alcotest.string
    "carol now owns 10 shares"
    "10"
    (Z.to_string
       (Candle_exchange.share_balance ~corp_id:"corp-kernel" ~holder_id:"carol" ex));
  let ex = unwrap (Candle_exchange.cancel_order ~order_id:"bid-1" ex) in
  Alcotest.check
    Alcotest.string
    "carol wallet restored to 38,000 after cancel"
    "38000"
    (Z.to_string (Candle_exchange.wallet_balance_milli ~keeper_id:"carol" ex));
  let ex =
    unwrap
      (Candle_exchange.credit_corp_treasury
         ~corp_id:"corp-kernel"
         ~amount_milli:(Z.of_int 1_001)
         ~memo:"goal:verified-payout"
         ex)
  in
  let ex, payouts =
    unwrap
      (Candle_exchange.distribute_dividend
         ~corp_id:"corp-kernel"
         ~total_milli:(Z.of_int 1_001)
         ~memo:"dividend:q4"
         ex)
  in
  let dividend_sum =
    List.fold_left
      (fun acc (p : Candle_exchange.dividend_payout) -> Z.add acc p.paid_milli)
      Z.zero
      payouts
  in
  Alcotest.check
    Alcotest.string
    "every single milli-credit distributed cleanly"
    "1001"
    (Z.to_string dividend_sum);
  List.iter (fun (p : Candle_exchange.dividend_payout) ->
    let div_json = Candle_exchange.dividend_payout_to_yojson p in
    Alcotest.(check string) "payment recipient" p.holder_id (text "holder_id" div_json);
    Alcotest.(check string) "exact payment" (Z.to_string p.paid_milli) (text "paid_milli" div_json))
    payouts;
  let passed, approval_bps =
    unwrap
      (Candle_exchange.check_governance_quorum
         ~corp_id:"corp-kernel"
         ~approving_holders:[ "alice"; "carol" ]
         ~quorum_bps:6_000
         ex)
  in
  Alcotest.check Alcotest.bool "60% coalition passes 6000 bps quorum" true passed;
  Alcotest.check Alcotest.int "alice(50%) + carol(10%) = 6000 bps" 6_000 approval_bps;
  let circulating = unwrap (Candle_exchange.verify_trial_balance ex) in
  Alcotest.check
    Alcotest.string
    "double-entry trial balance equals 251,001 milli issued"
    "251001"
    (Z.to_string circulating);
  let corp = unwrap (Candle_exchange.get_corporation ~corp_id:"corp-kernel" ex) in
  let fields = Candle_exchange.corporation_to_yojson corp |> Yojson.Safe.Util.to_assoc in
  Alcotest.(check bool) "no invented charter" false (List.mem_assoc "charter_digest" fields);
  Alcotest.(check int) "reported incorporation quorum" corp.quorum_bps
    (Yojson.Safe.Util.to_int (List.assoc "quorum_bps" fields));
  let entries = Candle_exchange.journal_entries ex in
  List.iter (fun (entry : Candle_exchange.journal_entry) ->
    let row = Candle_exchange.journal_entry_to_yojson entry in
    Alcotest.(check int) "posting sequence" entry.seq Yojson.Safe.Util.(row |> member "seq" |> to_int);
    Alcotest.(check string) "posting amount" (Z.to_string entry.amount_milli) (text "amount_milli" row))
    entries
;;

let () =
  Alcotest.run
    "Candle_exchange"
    [ ( "book"
      , [ Alcotest.test_case
            "CDA matching, escrow refund, dividend and trial balance"
            `Quick
            test_candle_exchange_cda_dividend_and_trial_balance
        ] )
    ]
;;
