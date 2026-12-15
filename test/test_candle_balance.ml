open Alcotest
let at text = match Candle_time.of_rfc3339 text with Ok value -> value | Error detail -> fail detail
let now = at "2026-09-29T00:00:00Z"
let policy : Candle_event.t = {at=now;body=Candle_event.Half_life_set Candle_decay.Off}
let payment ?(keeper="keeper") ?(deduction_rate=0) ?(overdue_hours=0) goal amount =
  match Candle_payment.make ~distribution:{Candle_math.share_rounding=Candle_math.Largest_remainder;tie_break=Candle_math.Name_ascending;deduction_rounding=Candle_math.Floor}
    ~identity:{goal_id=goal;request_id="request";verification_run_id="verified"}
    ~grade:(Option.get (Candle_grade.of_string "trivial")) ~total_milli:amount
    ~grade_trace:{run_id="grade";slot_id="slot"}
    ~relations:[{task_id="task";relation=Candle_appraisal.Related;trace={run_id="relation";slot_id="slot"}}]
    ~weights_trace:{run_id="weights";slot_id="slot"}
    ~weight_max:1 ~deduction_rate ~deduction_floor:0 ~overdue_hours
    ~weights:[keeper,1] with
  | Ok value -> value | Error detail -> fail detail
let row payment =
  let at = match Candle_time.of_rfc3339 "2026-09-29T00:00:00Z" with
    | Ok at -> at | Error detail -> fail detail in
  let line = match Candle_event.to_line {at;body=Candle_event.Paid payment} with
    | Ok line -> line | Error detail -> fail detail in
  match Candle_event.of_line line with Ok row -> row | Error detail -> fail detail
let state rows = match Candle_balance.of_events ~at:now (policy :: rows) with
  | Ok state -> state | Error error -> fail (Candle_balance.error_to_string error)
let test_cumulative_credit_boundary () =
  let amount = max_int / 1000 in
  let rows = List.init 1000 (fun i -> row (payment (string_of_int i) amount)) in
  let before = state rows in
  check int "all serialized payments accumulated exactly" (amount * 1000)
    (Candle_balance.balance before ~keeper:"keeper");
  let next = payment "overflow" amount in
  (match Candle_balance.credit before ~at:now next with
   | Error (Candle_balance.Balance_overflow "keeper") -> ()
   | Ok _ | Error _ -> fail "cumulative overflow was accepted");
  (match Candle_balance.of_events ~at:now (policy :: rows @ [row next]) with
   | Error (Candle_balance.Balance_overflow "keeper") -> ()
   | Ok _ | Error _ -> fail "an overflowing stored ledger was accepted");
  check int "refused credit preserves the prior balance" (amount * 1000)
    (Candle_balance.balance before ~keeper:"keeper")
let test_one_credit_per_goal () =
  let paid = payment "goal" 1000 in
  let before = state [row paid] in
  (match Candle_balance.credit before ~at:now (payment "goal" 2000) with
   | Error (Candle_balance.Duplicate_payment "goal") -> ()
   | Ok _ | Error _ -> fail "a repeated Goal payment was accepted");
  check int "duplicate did not credit again" 1000
    (Candle_balance.balance before ~keeper:"keeper");
  check int "unmentioned Keeper has zero credit" 0
    (Candle_balance.balance before ~keeper:"other")
(* The boundary is the whole balance: one milli-candle more is refused with
   the exact amounts, the whole balance is spendable, and a stored overspend
   does not replay. *)
let test_a_purchase_beyond_the_balance_is_refused () =
  let funded = row (payment "funded" 1000) in
  let credited = state [funded] in
  let item = match Keeper_portrait_item.of_id "crown" with
    | Some item -> item | None -> fail "catalog fixture missing" in
  (match Candle_balance.purchase credited ~at:now ~keeper:"keeper" ~item ~amount_milli:1001 with
   | Error (Candle_balance.Insufficient_balance {keeper; available_milli; required_milli}) ->
     check string "refused wallet" "keeper" keeper;
     check int "available amount" 1000 available_milli;
     check int "required amount" 1001 required_milli
   | Ok _ | Error _ -> fail "an overspend was accepted");
  (match Candle_balance.purchase credited ~at:now ~keeper:"other" ~item ~amount_milli:1 with
   | Error (Candle_balance.Insufficient_balance {available_milli = 0; _}) -> ()
   | Ok _ | Error _ -> fail "a wallet with no credit bought an item");
  let spent = match Candle_balance.purchase credited ~at:now ~keeper:"keeper" ~item ~amount_milli:1000 with
    | Ok state -> state | Error error -> fail (Candle_balance.error_to_string error) in
  check int "the whole balance can be spent" 0 (Candle_balance.balance spent ~keeper:"keeper");
  let overspend : Candle_event.t =
    {at=now;body=Candle_event.Purchased {keeper="keeper";item;amount_milli=1001; equipped = false}} in
  (match Candle_balance.of_events ~at:now [policy; funded; overspend] with
   | Error (Candle_balance.Insufficient_balance {required_milli = 1001; _}) -> ()
   | Ok _ | Error _ -> fail "a stored overspend was replayed")
let test_supply_tracks_actual_currency () =
  let paid = payment ~deduction_rate:500 ~overdue_hours:1 "deducted" 1001 in
  let credited = state [row paid] in
  let supply = Candle_balance.supply credited in
  check string "issuance uses actual post-deduction allocation" "500" supply.issued_milli;
  let item = match Keeper_portrait_item.of_id "glasses" with
    | Some item -> item | None -> fail "catalog fixture missing" in
  let bought = match Candle_balance.purchase credited ~at:now ~keeper:"keeper" ~item ~amount_milli:200 with
    | Ok value -> value | Error error -> fail (Candle_balance.error_to_string error) in
  let supply = Candle_balance.supply bought in
  check string "purchase burns its recorded debit" "200" supply.burned_milli;
  check string "remaining circulation equals wallet" "300" supply.circulating_milli;
  (match Candle_balance.purchase bought ~at:now ~keeper:"keeper" ~item ~amount_milli:1 with
   | Error (Candle_balance.Already_owned _) -> ()
   | Ok _ | Error _ -> fail "duplicate purchase accepted");
  check bool "refused purchase does not burn currency" true (Candle_balance.supply bought = supply);
  let json = Candle_observation.to_json (Candle_observation.Ready supply) in
  check bool "exact supply wire round trips" true
    (Candle_observation.of_json json = Ok (Candle_observation.Ready supply));
  let inconsistent = `Assoc ["status", `String "ready";
    "issued_milli", `String "500"; "burned_milli", `String "200";
    "circulating_milli", `String "301"] in
  (match Candle_observation.of_json inconsistent with
   | Error _ -> () | Ok _ -> fail "inconsistent currency supply accepted");
  List.iter (fun amount -> match Candle_observation.amount_of_json (`String amount) with
    | Error _ -> () | Ok _ -> fail "noncanonical amount accepted")
    ["";"01";"-1";"1.0";"1e3";" 1"]

let test_supply_above_machine_integer () =
  let amount = max_int / 1000 in
  let rows = List.init 1001 (fun i ->
    row (payment ~keeper:(if i < 1000 then "keeper" else "other")
      ("supply-" ^ string_of_int i) amount)) in
  let supply = Candle_balance.supply (state rows) in
  let expected = Int64.(to_string (mul (of_int amount) 1001L)) in
  check string "valid separate wallets can issue above max_int" expected supply.issued_milli;
  check string "all issuance remains circulating" expected supply.circulating_milli;
  check string "no purchase means no burn" "0" supply.burned_milli;
  check bool "wire preserves above-machine amount" true
    (Candle_observation.of_json (Candle_observation.to_json (Candle_observation.Ready supply))
      = Ok (Candle_observation.Ready supply))

let test_historical_half_life_controls_purchase_and_supply () =
  let t0 = now and t1 = at "2026-09-29T01:00:00Z"
  and t2 = at "2026-09-29T02:00:00Z" and t3 = at "2026-09-29T03:00:00Z"
  and t8 = at "2026-09-29T08:00:00Z" in
  let item = match Keeper_portrait_item.of_id "glasses" with Some item -> item | None -> fail "item missing" in
  let rows : Candle_event.t list =
    [ {at=t0;body=Candle_event.Half_life_set Candle_decay.Off}
    ; {at=t0;body=Candle_event.Paid (payment "decay-funded" 1000)}
    ; {at=t1;body=Candle_event.Half_life_set (Candle_decay.Hours 1)}
    ; {at=t2;body=Candle_event.Purchased {keeper="keeper";item;amount_milli=400; equipped = false}}
    ; {at=t3;body=Candle_event.Half_life_set Candle_decay.Off} ] in
  let projected = match Candle_balance.of_events ~at:t8 rows with
    | Ok state -> state | Error error -> fail (Candle_balance.error_to_string error) in
  check int "Off funds start declining only at the recorded Hours boundary" 50
    (Candle_balance.balance projected ~keeper:"keeper");
  check (list string) "decay preserves the purchased accessory" ["glasses"]
    (List.map Keeper_portrait_item.id (Candle_balance.owned projected ~keeper:"keeper"));
  let supply = Candle_balance.supply projected in
  check string "issuance stays a historical fact" "1000" supply.issued_milli;
  check string "stored purchase and derived decay are both burned" "950" supply.burned_milli;
  check string "circulation equals the remaining wallet" "50" supply.circulating_milli;
  let bytes = List.map (fun row -> match Candle_event.to_line row with Ok line -> line | Error detail -> fail detail) rows in
  let decoded = List.map (fun line -> match Candle_event.of_line line with Ok row -> row | Error detail -> fail detail) bytes in
  check bool "replay after restart uses recorded policies and stored debit" true
    (Candle_balance.of_events ~at:t8 decoded = Ok projected)

let test_observation_and_nonmoney_events_do_not_change_decay () =
  let t1 = at "2026-09-29T01:00:00Z" and t2 = at "2026-09-29T02:00:00Z" in
  let rows : Candle_event.t list =
    [ {at=now;body=Candle_event.Half_life_set (Candle_decay.Hours 1)}
    ; {at=now;body=Candle_event.Paid (payment "quiet-wallet" 1000)}
    ; {at=now;body=Candle_event.Paid (payment ~keeper:"other" "active-wallet" 1000)} ] in
  let fold at rows = match Candle_balance.of_events ~at rows with
    | Ok state -> state | Error error -> fail (Candle_balance.error_to_string error) in
  let observed = fold t1 rows in
  check int "first half-life observation" 500 (Candle_balance.balance observed ~keeper:"keeper");
  let later = fold t2 rows in
  let item = match Keeper_portrait_item.of_id "glasses" with Some item -> item | None -> fail "item missing" in
  let with_activity = rows @
    [{Candle_event.at=t1;body=Candle_event.Purchased {keeper="other";item;amount_milli=100; equipped = false}};
     {Candle_event.at=t1;body=Candle_event.Equipped {keeper="keeper";slot=Keeper_portrait_item.slot item;choice=Candle_event.Default}}] in
  check int "unrelated purchase and equipment do not segment this wallet" 250
    (Candle_balance.balance (fold t2 with_activity) ~keeper:"keeper");
  let with_new_policy =
    with_activity @ [{Candle_event.at=t1;body=Candle_event.Half_life_set Candle_decay.Off}]
  in
  let after_policy = fold t2 with_new_policy in
  let last keeper =
    Option.map Candle_time.to_rfc3339 (Candle_balance.last_event_at after_policy ~keeper)
  in
  check (option string) "policy, equipment and reads leave the payment time intact"
    (Some (Candle_time.to_rfc3339 now)) (last "keeper");
  check (option string) "the purchase is the other wallet's last event"
    (Some (Candle_time.to_rfc3339 t1)) (last "other");
  check int "the policy boundary still closes the preceding decay interval" 500
    (Candle_balance.balance after_policy ~keeper:"keeper");
  check int "observing never commits a rounding boundary" 250
    (Candle_balance.balance later ~keeper:"keeper");
  check int "earlier projection is immutable" 500 (Candle_balance.balance observed ~keeper:"keeper")

let test_money_requires_policy_and_known_time () =
  let paid = payment "explicit-policy" 1000 in
  (match Candle_balance.of_events ~at:now [row paid] with
   | Error Candle_balance.Missing_half_life -> ()
   | _ -> fail "money with no explicit policy was admitted");
  let historical = [policy;row paid] in
  (match Candle_balance.of_events ~at:(at "2026-09-28T23:59:59Z") historical with
   | Error (Candle_balance.Clock_reversed _) -> ()
   | _ -> fail "a backwards monetary observation invented a balance");
  let current = state [row paid] in
  check int "failed observation does not consume money" 1000
    (Candle_balance.balance current ~keeper:"keeper")

let test_policy_clock_before_first_wallet () =
  let t1 = at "2026-09-29T01:00:00Z" and t2 = at "2026-09-29T02:00:00Z" in
  let hours at : Candle_event.t = {at;body=Candle_event.Half_life_set (Candle_decay.Hours 1)} in
  let payment at : Candle_event.t = {at;body=Candle_event.Paid (payment "first-wallet-clock" 1000)} in
  List.iter (fun (at,rows) -> match Candle_balance.of_events ~at rows with
    | Error (Candle_balance.Clock_reversed _) -> ()
    | _ -> fail "a reversed policy clock was accepted before the first wallet")
    [ t1,[hours t2]
    ; t2,[hours t2;payment t1]
    ; t2,[hours t2;hours t1]
    ; t2,[policy;hours t2;payment t1]
    ];
  match Candle_balance.of_events ~at:t2 [hours t1;payment t1;hours t1] with
  | Error error -> fail (Candle_balance.error_to_string error)
  | Ok state -> check int "equal-time policy and funding retain one half-life interval" 500
      (Candle_balance.balance state ~keeper:"keeper")

let test_wallet_decay_and_policy_observation () =
  let t0 = now
  and t1 = at "2026-09-29T01:00:00Z"
  and t2 = at "2026-09-29T02:00:00Z"
  and t3 = at "2026-09-29T03:00:00Z" in
  let item = match Keeper_portrait_item.of_id "glasses" with
    | Some item -> item | None -> fail "item missing" in
  let rows : Candle_event.t list =
    [ { at = t0; body = Candle_event.Half_life_set (Candle_decay.Hours 1) }
    ; { at = t0; body = Candle_event.Paid (payment ~keeper:"keeper-a" "goal-1" 1000) }
    ; { at = t1; body = Candle_event.Purchased { keeper = "keeper-a"; item; amount_milli = 200; equipped = false } }
    ; { at = t2; body = Candle_event.Granted { keeper = "keeper-b"; amount_milli = 400; reason = "bonus" } }
    ] in
  let at_t1 = match Candle_balance.of_events ~at:t1 (List.filter (fun (e : Candle_event.t) -> Candle_time.compare e.at t1 <= 0) rows) with
    | Ok state -> state | Error error -> fail (Candle_balance.error_to_string error) in
  check bool "active half_life is Hours 1" true
    (Candle_balance.half_life at_t1 = Some (Candle_decay.Hours 1));
  check int "keeper-a balance after 1h decay (500) and 200 purchase" 300
    (Candle_balance.balance at_t1 ~keeper:"keeper-a");
  check string "keeper-a cumulative decayed_milli after 1h" "500"
    (Z.to_string (Candle_balance.decayed_milli at_t1 ~keeper:"keeper-a"));
  check (option string) "keeper-a last_event_at is t1" (Some (Candle_time.to_rfc3339 t1))
    (Option.map Candle_time.to_rfc3339 (Candle_balance.last_event_at at_t1 ~keeper:"keeper-a"));
  check string "unmentioned keeper has 0 decayed_milli" "0"
    (Z.to_string (Candle_balance.decayed_milli at_t1 ~keeper:"keeper-b"));
  check (option string) "unmentioned keeper has None last_event_at" None
    (Option.map Candle_time.to_rfc3339 (Candle_balance.last_event_at at_t1 ~keeper:"keeper-b"));
  let at_t2 = match Candle_balance.of_events ~at:t2 rows with
    | Ok state -> state | Error error -> fail (Candle_balance.error_to_string error) in
  (* At t2: keeper-a had 300 at t1, decays 1h -> 150 (lost another 150, total decayed = 650).
     keeper-b granted 400 at t2 -> balance 400, decayed 0. *)
  check int "keeper-a balance at t2" 150 (Candle_balance.balance at_t2 ~keeper:"keeper-a");
  check string "keeper-a cumulative decayed at t2" "650"
    (Z.to_string (Candle_balance.decayed_milli at_t2 ~keeper:"keeper-a"));
  let summary_t2 = Candle_balance.supply_summary at_t2 in
  check string "total_supply_milli at t2 is 150 + 400 = 550" "550"
    (Z.to_string summary_t2.total_supply_milli);
  check int "active_keepers at t2 is 2" 2 summary_t2.active_keepers;
  let summary_t3 = match Candle_balance.supply_summary_at at_t2 ~now:t3 with
    | Ok s -> s | Error error -> fail (Candle_balance.error_to_string error) in
  (* At t3 (1h after t2): keeper-a 150 -> 75, keeper-b 400 -> 200. Total = 275, active = 2. *)
  check string "supply_summary_at t3 decays both active keepers" "275"
    (Z.to_string summary_t3.total_supply_milli);
  check int "active_keepers at t3 remains 2" 2 summary_t3.active_keepers;
  let summary_t3_filtered =
    match Candle_balance.supply_summary_at ~min_active_balance_milli:100 at_t2 ~now:t3 with
    | Ok s -> s
    | Error error -> fail (Candle_balance.error_to_string error)
  in
  check string "total_supply_milli still sums all positive wallets" "275"
    (Z.to_string summary_t3_filtered.total_supply_milli);
  check int "only keepers >= min_active_balance_milli count as active" 1
    summary_t3_filtered.active_keepers

(* A reader holding the fold's basis draws what the server
   would fold at the same instant, through policy boundaries and for Keepers
   with and without a balance. *)
let test_the_decay_basis_folds_to_the_same_values_later () =
  let t1 = at "2026-09-29T01:00:00Z" and t2 = at "2026-09-29T02:00:00Z"
  and t3 = at "2026-09-29T03:00:00Z" in
  let item = match Keeper_portrait_item.of_id "glasses" with Some item -> item | None -> fail "item missing" in
  let ledgers : (string * Candle_event.t list * string list) list =
    [ ( "two wallets under one half-life"
      , [ {at=now;body=Candle_event.Half_life_set (Candle_decay.Hours 1)}
        ; {at=now;body=Candle_event.Paid (payment "quiet-wallet" 1000)}
        ; {at=t1;body=Candle_event.Paid (payment ~keeper:"other" "active-wallet" 777)} ]
      , [ "2026-09-29T01:00:00Z"; "2026-09-29T01:20:07Z"; "2026-09-29T02:00:00Z"
        ; "2026-09-30T13:45:59Z" ] )
    ; ( "half-life switched on and off"
      , [ {at=now;body=Candle_event.Half_life_set Candle_decay.Off}
        ; {at=now;body=Candle_event.Paid (payment "decay-funded" 1000)}
        ; {at=t1;body=Candle_event.Half_life_set (Candle_decay.Hours 1)}
        ; {at=t2;body=Candle_event.Purchased {keeper="keeper";item;amount_milli=400; equipped = false}}
        ; {at=t3;body=Candle_event.Half_life_set Candle_decay.Off} ]
      , [ "2026-09-29T03:00:00Z"; "2026-09-29T08:00:00Z" ] ) ] in
  List.iter (fun (label, rows, instants) ->
      let basis = match Candle_decay_basis.of_events rows with
        | Ok basis -> basis | Error error -> fail (Candle_balance.error_to_string error) in
      check bool (label ^ ": the basis reads back as written") true
        (Candle_decay_basis.of_json (Candle_decay_basis.to_json basis) = Ok basis);
      List.iter (fun text ->
          let instant = at text in
          let folded = match Candle_balance.of_events ~at:instant rows with
            | Ok state -> state | Error error -> fail (Candle_balance.error_to_string error) in
          List.iter (fun keeper ->
              match Candle_decay_basis.balance_at basis ~keeper ~at:instant with
              | Ok balance ->
                check int (String.concat " " [label; text; keeper])
                  (Candle_balance.balance folded ~keeper) balance
              | Error error -> fail (Candle_decay.error_to_string error))
            [ "keeper"; "other"; "nobody" ];
          match Candle_decay_basis.supply_at basis ~at:instant with
          | Ok supply ->
            let expected = Candle_balance.supply folded in
            check string (String.concat " " [label; text; "issued"]) expected.issued_milli supply.issued_milli;
            check string (String.concat " " [label; text; "burned"]) expected.burned_milli supply.burned_milli;
            check string (String.concat " " [label; text; "circulating"])
              expected.circulating_milli supply.circulating_milli
          | Error error -> fail (Candle_decay.error_to_string error))
        instants)
    ledgers

let test_the_decay_basis_refuses_what_the_fold_refuses () =
  (match Candle_decay_basis.of_events [row (payment "goal" 1000)] with
   | Error Candle_balance.Missing_half_life -> ()
   | Ok _ | Error _ -> fail "a wallet without a half-life was given a basis");
  let basis = match Candle_decay_basis.of_events [policy; row (payment "goal" 1000)] with
    | Ok basis -> basis | Error error -> fail (Candle_balance.error_to_string error) in
  (match Candle_decay_basis.balance_at basis ~keeper:"keeper" ~at:(at "2026-09-28T23:00:00Z") with
   | Error Candle_decay.Reversed_interval -> ()
   | Ok _ | Error _ -> fail "a time before the last balance event was answered");
  let refused label json =
    match Candle_decay_basis.of_json (Yojson.Safe.from_string json) with
    | Error _ -> ()
    | Ok _ -> fail label in
  refused "a half-life without a wallet"
    {|{"issued_milli":"0","burned_milli":"0","half_life":"off","keepers":[]}|};
  refused "a wallet without a half-life"
    {|{"issued_milli":"1","burned_milli":"0","half_life":null,"keepers":[{"name":"a","since":"2026-09-29T00:00:00Z","amount_milli":"1"}]}|};
  refused "Keepers out of order"
    {|{"issued_milli":"2","burned_milli":"0","half_life":"off","keepers":[{"name":"b","since":"2026-09-29T00:00:00Z","amount_milli":"1"},{"name":"a","since":"2026-09-29T00:00:00Z","amount_milli":"1"}]}|};
  refused "wallets that do not hold issued less burned"
    {|{"issued_milli":"5","burned_milli":"0","half_life":"off","keepers":[{"name":"a","since":"2026-09-29T00:00:00Z","amount_milli":"1"}]}|};
  refused "an unknown field"
    {|{"issued_milli":"0","burned_milli":"0","half_life":null,"keepers":[],"extra":1}|}

let () = run "candle_balance"
  ["ledger credits", [test_case "serialized payments cannot overflow a balance" `Quick test_cumulative_credit_boundary;
    test_case "a Goal is credited once" `Quick test_one_credit_per_goal;
    test_case "a purchase beyond the balance is refused" `Quick test_a_purchase_beyond_the_balance_is_refused;
    test_case "deduction and purchases conserve actual currency" `Quick test_supply_tracks_actual_currency;
    test_case "aggregate supply exceeds machine integer without wrapping" `Quick test_supply_above_machine_integer;
    test_case "recorded half-life changes preserve purchases and supply" `Quick test_historical_half_life_controls_purchase_and_supply;
    test_case "observations and other activity do not alter wallet decay" `Quick test_observation_and_nonmoney_events_do_not_change_decay;
    test_case "money requires explicit policy and known time" `Quick test_money_requires_policy_and_known_time;
    test_case "policy chronology is enforced before the first wallet" `Quick test_policy_clock_before_first_wallet;
    test_case "wallet decay and policy observation track cumulative decay and supply summary" `Quick test_wallet_decay_and_policy_observation;
    test_case "the decay basis folds to the same values later" `Quick test_the_decay_basis_folds_to_the_same_values_later;
    test_case "the decay basis refuses what the fold refuses" `Quick test_the_decay_basis_refuses_what_the_fold_refuses]]
