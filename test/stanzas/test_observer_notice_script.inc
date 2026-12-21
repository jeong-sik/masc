; The observer-notice scripts the Dashboard harness plays: each step's notices
; are derived from its inputs through the server's parser and mapping, and each
; step that names a change is done in a test workspace. The computed reads are
; asked with the Dashboard's own query texts.

(test
 (name test_observer_notice_script)
 (modules test_observer_notice_script observer_notice_steps
  observer_notice_computed)
 (deps
  (glob_files ../dashboard/src/core/observer-notice-scripts/*.json)
  ../dashboard/src/__generated__/KeeperToolApprovalsQuery.graphql.ts
  ../dashboard/src/__generated__/DashboardGateQueueQuery.graphql.ts
  ../dashboard/src/__generated__/PulseDataKeepersQuery.graphql.ts
  ../dashboard/src/__generated__/PatchbayRelayQuery.graphql.ts
  ../dashboard/src/__generated__/persisted-documents.json)
 (libraries alcotest masc.keeper_approval masc.patchbay masc.patchbay_stage
  masc_test_deps))
