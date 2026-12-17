; The observer-notice scripts the Dashboard harness plays: each step's notices
; are derived from its inputs through the server's parser and mapping.

(test
 (name test_observer_notice_script)
 (modules test_observer_notice_script)
 (deps
  (glob_files ../dashboard/src/core/observer-notice-scripts/*.json))
 (libraries masc masc_server masc.keeper_approval masc.sse_event alcotest yojson))
