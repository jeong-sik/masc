(* test_keeper_connector_attention_batch.ml — conversation-batched
   stimulus intake.

   Live data (2026-08-08..08-13) showed every delivered continuation
   obligation (48/48) bound 1:1 to a single distinct inbound message: a turn
   admitted exactly one Connector_attention stimulus, so a
   backlog of N pending messages in the same conversation took N turns to
   drain, and inbound-to-reply lag grew monotonically (438s to 4,461s,
   median 1,533s) as live traffic outran the one-per-turn drain rate.

   This suite pins the fix: once [heartbeat_event_intake]'s primary
   selection is a [Connector_attention] stimulus, it drains every OTHER
   pending [Connector_attention] stimulus for the same conversation into the
   same turn, in arrival order — and the durable queue
   lifecycle applies to every admitted member, not only the primary: a turn
   completion acknowledges the delivered connector batch and a turn failure
   retains it. HITL cohorts additionally require each input's own continuation
   receipt before its exact queue selection is acknowledged. *)

let () =
  Alcotest.run
    "keeper_connector_attention_batch"
    (List.concat
       [ Test_keeper_connector_attention_batch_clock.suites
       ; Test_keeper_connector_attention_batch_cohorts.suites
       ; Test_keeper_connector_attention_batch_approvals.suites
       ; Test_keeper_connector_attention_batch_unread.suites
       ; Test_keeper_connector_attention_batch_settlement.suites
       ])
