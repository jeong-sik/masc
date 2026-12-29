open Alcotest

module Ledger = Masc.Workspace_memory_ledger
module Observe_metrics = Masc.Keeper_workspace_memory_observation_metrics
module Store = Masc.Otel_metric_store

let briefing_name = Keeper_metrics.to_string Keeper_metrics.WorkspaceMemoryBriefingBytes
let claims_name = Keeper_metrics.to_string Keeper_metrics.WorkspaceMemoryLedgerClaims

let available ~claim_count briefing =
  Ledger.Available
    { ledger_sha256 = String.make 64 'a'
    ; claim_count
    ; conflict_count = 0
    ; source = World_database
    ; briefing
    }

let labels = [ "keeper", "reader" ]
let briefing_bytes () = Store.get_metric_value briefing_name ~labels ()
let claims () = Store.get_metric_value claims_name ~labels ()
let bytes_of text = Some (Float.of_int (String.length text))

let test_records_bytes_and_claims () =
  let text = "the claims the World digest lists" in
  Observe_metrics.record ~keeper_name:"reader" (available ~claim_count:3 (Some text));
  Observe_metrics.record ~keeper_name:"another" (available ~claim_count:1 (Some "other"));
  check (option (float 0.0)) "the briefing's bytes are recorded" (bytes_of text) (briefing_bytes ());
  check (option (float 0.0)) "claim count recorded alongside" (Some 3.0) (claims ())

let test_unmeasured_briefing_keeps_last_size () =
  let text = "last body that was measured" in
  Observe_metrics.record ~keeper_name:"reader" (available ~claim_count:2 (Some text));
  Observe_metrics.record ~keeper_name:"reader" (available ~claim_count:7 None);
  check (option (float 0.0)) "no briefing records no size" (bytes_of text) (briefing_bytes ());
  check (option (float 0.0)) "the claim count still follows the ledger" (Some 7.0) (claims ())

let test_missing_ledger_records_nothing () =
  let text = "body before the ledger went away" in
  Observe_metrics.record ~keeper_name:"reader" (available ~claim_count:5 (Some text));
  Observe_metrics.record ~keeper_name:"reader" Ledger.Missing;
  Observe_metrics.record ~keeper_name:"reader" (Ledger.Unavailable "ledger.json: denied");
  check (option (float 0.0)) "missing ledger leaves the briefing size" (bytes_of text) (briefing_bytes ());
  check (option (float 0.0)) "missing ledger leaves the claim count" (Some 5.0) (claims ())

let () =
  run "keeper_workspace_memory_observation_metrics"
    [ ( "record"
      , [ test_case "briefing bytes and claim count" `Quick test_records_bytes_and_claims
        ; test_case "an unmeasured briefing keeps the last size" `Quick
            test_unmeasured_briefing_keeps_last_size
        ; test_case "missing ledger records nothing" `Quick
            test_missing_ledger_records_nothing
        ] )
    ]
