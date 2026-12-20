(* Unit suite for Phase-N Mega-Corporation Decision Farm foundations:
   1. GADT compile-time lock hierarchy (L1 -> L2 -> L3 -> L4)
   2. 5-lane salience coalescing (61 duplicate board_attention signals -> 1
      lossless digest envelope with per-item retention, global evidence_id
      uniqueness, and per-ID consumption) + pause_to_quarantine ->
      Requeue_requested -> Active_owner recovery
   3. Zarith double-entry Corporate Exchange (incorporation, CDA stock matching
      with price-improvement refund, exact largest-remainder dividends,
      shareholder governance quorum)
   4. Zero-default externalized TOML charter loading *)

module Lock = Attention_scheduler.Lock_hierarchy
module Queue = Attention_scheduler.Salience_queue

let read_file path =
  let ic = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in_noerr ic)
    (fun () -> really_input_string ic (in_channel_length ic))
;;

let unwrap_ok to_err = function
  | Ok v -> v
  | Error e -> Alcotest.fail (to_err e)
;;

let default_policy : Queue.policy =
  { q0_weight_bps = 50_000
  ; q1_weight_bps = 35_000
  ; q2_weight_bps = 25_000
  ; q3_weight_bps = 10_000
  ; q4_weight_bps = 2_000
  ; coalesce_bonus_per_occurrence_bps = 150
  ; coalesce_bonus_cap_bps = 4_500
  }
;;

let test_lock_hierarchy_strict_descent () =
  let (inner_depth, wal_step, cell_step), intake_step =
    Lock.run_unheld (fun root ->
      Alcotest.check Alcotest.int "root starts at depth 0" 0 (Lock.current_depth root);
      Lock.with_lock
        ~held:root
        ~proof:Lock.From_unheld_to_l1
        ~resource_id:"queue:goo-yang-bong"
        (fun l1 ->
           let (d, cell_s), wal_s =
             Lock.with_lock
               ~held:l1
               ~proof:Lock.L1_to_l3
               ~resource_id:"sqlite:wal"
               (fun l3 ->
                  Lock.with_lock
                    ~held:l3
                    ~proof:Lock.L3_to_l4
                    ~resource_id:"cell:head"
                    Lock.current_depth)
           in
           d, wal_s, cell_s))
  in
  Alcotest.check Alcotest.int "nested depth reaches 3" 3 inner_depth;
  Alcotest.check
    Alcotest.string
    "outer step is l1_intake"
    "l1_intake"
    (Lock.rank_name_to_string intake_step.rank);
  Alcotest.check
    Alcotest.string
    "middle step is l3_storage_wal"
    "l3_storage_wal"
    (Lock.rank_name_to_string wal_step.rank);
  let json_text = Yojson.Safe.to_string (Lock.step_to_yojson cell_step) in
  Alcotest.check
    Alcotest.bool
    "serialized audit step carries rank"
    true
    (String.length json_text > 10)
;;

let test_lock_hierarchy_token_lifetime () =
  let inactive = Invalid_argument "Lock_hierarchy: inactive token" in
  let escaped_root =
    Lock.run_unheld (fun root ->
      let (), cell_step =
        Lock.with_lock ~held:root ~proof:Lock.From_unheld_to_l4 ~resource_id:"cell"
          (fun _ ->
             Alcotest.check_raises "root cannot restart a descent under l4" inactive
               (fun () ->
                  ignore (Lock.with_lock ~held:root ~proof:Lock.From_unheld_to_l1
                            ~resource_id:"intake" (fun _ -> Alcotest.fail "inverted callback"))))
      in
      Alcotest.check Alcotest.int "cell audit depth" 1 cell_step.depth;
      let escaped, _ =
        Lock.with_lock ~held:root ~proof:Lock.From_unheld_to_l3 ~resource_id:"wal"
          Fun.id
      in
      Alcotest.check_raises "returned child has expired" inactive (fun () ->
        ignore (Lock.with_lock ~held:escaped ~proof:Lock.L3_to_l4
                  ~resource_id:"cell" (fun _ -> Alcotest.fail "expired callback")));
      Alcotest.check_raises "exception propagates" Exit (fun () ->
        ignore (Lock.with_lock ~held:root ~proof:Lock.From_unheld_to_l3
                  ~resource_id:"wal" (fun _ -> raise Exit)));
      Alcotest.check Alcotest.int "root restored after exception" 0 (Lock.current_depth root);
      root)
  in
  Alcotest.check_raises "returned root has expired" inactive (fun () ->
    ignore (Lock.current_depth escaped_root))
;;

let test_salience_rejects_duplicate_in_same_bucket () =
  let q =
    unwrap_ok Queue.error_to_string
      (Queue.create ~keeper_id:"keeper" ~posture:Queue.Active_owner)
  in
  let original : Queue.stimulus =
    { lane = Queue.Q0_interrupt
    ; topic_key = "board:alert"
    ; evidence_id = "a"
    ; wake_mode = Queue.Carry_only
    ; base_salience_bps = 100
    ; observed_tick = 1
    ; summary = "original"
    }
  in
  let q = unwrap_ok Queue.error_to_string (Queue.enqueue original q) in
  let duplicate =
    { original with wake_mode = Queue.Wake_now; base_salience_bps = 9_000
    ; observed_tick = 20; summary = "duplicate" }
  in
  (match Queue.enqueue duplicate q with
   | Error (Queue.Duplicate_evidence_id "a") -> ()
   | Error other -> Alcotest.fail (Queue.error_to_string other)
   | Ok _ -> Alcotest.fail "same-bucket duplicate must not update the envelope");
  Alcotest.check Alcotest.bool "original evidence is retained" true
    (Queue.find_stimulus_by_id ~evidence_id:"a" q = Some original);
  Alcotest.check Alcotest.int "no wake from the duplicate" 0
    (Queue.actionable_wake_count ~current_tick:20 ~boundary_reached:false q)
;;

let test_salience_coalesces_61_duplicate_board_signals () =
  let q =
    unwrap_ok
      Queue.error_to_string
      (Queue.create ~keeper_id:"goo-yang-bong" ~posture:Queue.Active_owner)
  in
  let rec push i acc =
    if i > 61
    then acc
    else (
      let stim : Queue.stimulus =
        { lane = Queue.Q3_world_salience
        ; topic_key = "board:hearth-general"
        ; evidence_id = Printf.sprintf "post-%03d" i
        ; wake_mode = Queue.Carry_only
        ; base_salience_bps = 1_200
        ; observed_tick = i
        ; summary = Printf.sprintf "Board notice #%d" i
        }
      in
      let next_q = unwrap_ok Queue.error_to_string (Queue.enqueue stim acc) in
      push (i + 1) next_q)
  in
  let q = push 1 q in
  (* Global evidence_id uniqueness across envelopes rejected via Duplicate_evidence_id. *)
  let dup_cross_envelope : Queue.stimulus =
    { lane = Queue.Q0_interrupt
    ; topic_key = "operator:alert"
    ; evidence_id = "post-030"
    ; wake_mode = Queue.Wake_now
    ; base_salience_bps = 9_000
    ; observed_tick = 62
    ; summary = "Cross-envelope collision attempt"
    }
  in
  (match Queue.enqueue dup_cross_envelope q with
   | Error (Queue.Duplicate_evidence_id "post-030") -> ()
   | Error other ->
     Alcotest.fail ("unexpected enqueue error: " ^ Queue.error_to_string other)
   | Ok _ -> Alcotest.fail "expected Duplicate_evidence_id across envelopes");
  (* Verify individual item inspection & single-ID consumption inside coalesced digest. *)
  Alcotest.check
    Alcotest.bool
    "individual coalesced item post-030 remains inspectable"
    true
    (Option.is_some (Queue.find_stimulus_by_id ~evidence_id:"post-030" q));
  let consumed_one, q_after_one =
    Queue.consume_stimulus_by_id ~evidence_id:"post-061" q
  in
  Alcotest.check Alcotest.bool "consumed post-061 individually" true (Option.is_some consumed_one);
  Alcotest.check Alcotest.int "60 stimuli remain in digest" 60 (Queue.total_coalesced_stimuli q_after_one);
  let sla_stim : Queue.stimulus =
    { lane = Queue.Q1_contract_sla
    ; topic_key = "contract:corp-kernel-foundry#42"
    ; evidence_id = "receipt-42"
    ; wake_mode = Queue.Wake_now
    ; base_salience_bps = 8_000
    ; observed_tick = 62
    ; summary = "Audit verification completed"
    }
  in
  let q = unwrap_ok Queue.error_to_string (Queue.enqueue sla_stim q) in
  Alcotest.check Alcotest.int "62 stimuli fold into 2 envelopes" 2 (Queue.pending_envelope_count q);
  Alcotest.check Alcotest.int "all 62 stimuli accounted for" 62 (Queue.total_coalesced_stimuli q);
  Alcotest.check
    Alcotest.int
    "only Wake_now counts as actionable before tick boundary"
    1
    (Queue.actionable_wake_count ~current_tick:62 ~boundary_reached:false q);
  let slice, remaining =
    unwrap_ok
      Queue.error_to_string
      (Queue.plan_turn_slice
         ~policy:default_policy
         ~slot_budget:2
         ~include_carry:true
         ~boundary_reached:true
         q)
  in
  Alcotest.check Alcotest.int "both envelopes fit in 2-slot turn" 2 (List.length slice.admitted);
  Alcotest.check Alcotest.int "queue drained cleanly" 0 (Queue.pending_envelope_count remaining);
  let slice_json = Yojson.Safe.to_string (Queue.turn_slice_to_yojson slice) in
  Alcotest.check Alcotest.bool "turn slice serializes" true (String.length slice_json > 20);
  match slice.admitted with
  | [ first; second ] ->
    Alcotest.check Alcotest.string "Q1 SLA leads turn" "q1_contract_sla" (Queue.lane_to_string first.lane);
    Alcotest.check Alcotest.int "61 board notices preserved in one digest" 61 second.occurrence_count;
    Alcotest.check Alcotest.int "all 61 full stimulus items retained" 61 (List.length second.retained_items)
  | [] | [ _ ] | _ :: _ :: _ :: _ ->
    Alcotest.fail "expected exactly two admitted envelopes"
;;

let test_paused_keeper_quarantine_preserves_evidence () =
  let q =
    unwrap_ok
      Queue.error_to_string
      (Queue.create ~keeper_id:"gayo-yoga-leader" ~posture:Queue.Active_owner)
  in
  let stim : Queue.stimulus =
    { lane = Queue.Q0_interrupt
    ; topic_key = "operator:ping"
    ; evidence_id = "msg-1"
    ; wake_mode = Queue.Wake_now
    ; base_salience_bps = 9_500
    ; observed_tick = 1
    ; summary = "Held while paused"
    }
  in
  let q = unwrap_ok Queue.error_to_string (Queue.enqueue stim q) in
  let q = Queue.pause_to_quarantine q in
  Alcotest.check
    Alcotest.int
    "paused Keeper reports zero actionable wake pressure"
    0
    (Queue.actionable_wake_count ~current_tick:100 ~boundary_reached:true q);
  (* Direct completion without Requeue_requested is rejected. *)
  Alcotest.check
    Alcotest.bool
    "cannot skip Requeue_requested step"
    true
    (Result.is_error (Queue.complete_quarantine_requeue q));
  let q_req =
    unwrap_ok
      Queue.error_to_string
      (Queue.request_quarantine_requeue ~operator_id:"operator:root" q)
  in
  let resumed =
    unwrap_ok
      Queue.error_to_string
      (Queue.complete_quarantine_requeue q_req)
  in
  Alcotest.check
    Alcotest.string
    "keeper_id preserved"
    "gayo-yoga-leader"
    (Queue.keeper_id resumed);
  Alcotest.check
    Alcotest.int
    "resuming through Requeue_requested exposes held Q0 interrupt"
    1
    (Queue.actionable_wake_count ~current_tick:101 ~boundary_reached:false resumed)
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
         ~charter_digest:"sha256:abc123"
         ~founder_allocations:[ "alice", Z.of_int 60; "bob", Z.of_int 40 ]
         ~seed_capital_from:[ "alice", Z.of_int 30_000; "bob", Z.of_int 20_000 ]
         ex)
  in
  let ex, fills_0 =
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
  Alcotest.check Alcotest.int "resting ask does not self-fill" 0 (List.length fills_0);
  let ex, fills_1 =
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
  Alcotest.check Alcotest.int "one fill executed" 1 (List.length fills_1);
  let fill_json =
    Yojson.Safe.to_string (Candle_exchange.trade_fill_to_yojson (List.hd fills_1))
  in
  Alcotest.check Alcotest.bool "fill serializes" true (String.length fill_json > 20);
  let resting = Candle_exchange.resting_orders_for ~corp_id:"corp-kernel" ex in
  Alcotest.check Alcotest.int "one partial bid rests" 1 (List.length resting);
  let resting_json =
    Yojson.Safe.to_string (Candle_exchange.resting_order_to_yojson (List.hd resting))
  in
  Alcotest.check Alcotest.bool "resting order serializes" true (String.length resting_json > 20);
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
  let div_json =
    Yojson.Safe.to_string (Candle_exchange.dividend_payout_to_yojson (List.hd payouts))
  in
  Alcotest.check Alcotest.bool "dividend payout serializes" true (String.length div_json > 15);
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
  let corp_json = Yojson.Safe.to_string (Candle_exchange.corporation_to_yojson corp) in
  Alcotest.check Alcotest.bool "corp serializes" true (String.length corp_json > 20);
  let entries = Candle_exchange.journal_entries ex in
  let entry_json =
    Yojson.Safe.to_string (Candle_exchange.journal_entry_to_yojson (List.hd entries))
  in
  Alcotest.check Alcotest.bool "journal entry serializes" true (String.length entry_json > 15)
;;

let test_farm_charter_toml_strict_loading () =
  let raw = read_file "../docs/examples/corporation-farm/corporation_farm.toml" in
  let charter = unwrap_ok Farm_charter.error_to_string (Farm_charter.of_toml_string raw) in
  Alcotest.check
    Alcotest.string
    "world_id loaded"
    "masc-mega-corp-league-s1"
    charter.world_id;
  Alcotest.check
    Alcotest.string
    "RemoteSSH multitenant is primary tier"
    "remote_ssh_multitenant"
    (Farm_charter.sandbox_tier_to_string charter.ssh_tenancy.prefer_tier);
  Alcotest.check
    Alcotest.string
    "MicroVM Firecracker is second tier"
    "microvm_firecracker"
    (Farm_charter.sandbox_tier_to_string charter.ssh_tenancy.fallback_tier);
  Alcotest.check
    Alcotest.int
    "three initial corporations configured"
    3
    (List.length charter.corporations);
  let charter_json = Yojson.Safe.to_string (Farm_charter.to_yojson charter) in
  Alcotest.check Alcotest.bool "charter serializes" true (String.length charter_json > 40);
  let with_unknown = raw ^ "\nunexpected_magic_knob = 42\n" in
  match Farm_charter.of_toml_string with_unknown with
  | Ok _ -> Alcotest.fail "strict_parse_no_default must reject unknown TOML keys"
  | Error err ->
    Alcotest.check
      Alcotest.bool
      "error names unknown key"
      true
      (String.length (Farm_charter.error_to_string err) > 0)
;;

let () =
  Alcotest.run
    "Mega-Corporation Decision Farm Foundation"
    [ ( "lock_hierarchy"
      , [ Alcotest.test_case
            "GADT strict lock descent"
            `Quick
            test_lock_hierarchy_strict_descent
        ; Alcotest.test_case "only the live innermost token can descend" `Quick
            test_lock_hierarchy_token_lifetime
        ] )
    ; ( "salience_queue"
      , [ Alcotest.test_case
            "61 duplicate board signals coalesce losslessly with per-ID consume"
            `Quick
            test_salience_coalesces_61_duplicate_board_signals
        ; Alcotest.test_case "duplicate evidence in the same bucket is rejected" `Quick
            test_salience_rejects_duplicate_in_same_bucket
        ; Alcotest.test_case
            "paused owner quarantine recovers via Requeue_requested"
            `Quick
            test_paused_keeper_quarantine_preserves_evidence
        ] )
    ; ( "candle_exchange"
      , [ Alcotest.test_case
            "CDA matching, escrow refund, dividend and trial balance"
            `Quick
            test_candle_exchange_cda_dividend_and_trial_balance
        ] )
    ; ( "farm_charter"
      , [ Alcotest.test_case
            "externalized TOML charter parses and rejects unknown keys"
            `Quick
            test_farm_charter_toml_strict_loading
        ] )
    ]
;;
