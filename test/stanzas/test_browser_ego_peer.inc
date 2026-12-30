(test
 (name test_browser_ego_peer)
 (modules
   test_browser_ego_peer
   test_browser_ego_peer_fixture
   test_browser_ego_peer_input
   test_browser_ego_peer_looks
   test_browser_ego_peer_navigation
   test_browser_ego_peer_reads
   test_browser_ego_peer_spaces
   test_browser_ego_peer_transfers)
 (libraries masc masc.agent_core.digest masc.browser_lane masc.browser_configuration masc.browser_outcome_laws masc.string_util alcotest yojson base64 unix masc.fs_compat)
 (deps test_browser_ego_raw_type.cjs browser_ego_page_events_source.cjs
       browser_ego_page_stand_in.js
       ../assets/browser/ego-page-events.js ../assets/browser/ego-type-window.js
       ../assets/browser/ego-native-error.js ../assets/browser/interact.js
       ../assets/browser/pointer-target.js))

(test
 (name test_browser_ego_input_release)
 (modules test_browser_ego_input_release)
 (libraries masc alcotest))

(rule
 (alias runtest-test_browser_ego_target)
 (deps test_browser_ego_target.cjs ../lib/browser_ego_peer.ml)
 (action (run node %{dep:test_browser_ego_target.cjs})))

(rule
 (alias runtest-test_browser_ego_upload)
 (deps test_browser_ego_upload.cjs ../lib/browser_ego_peer.ml)
 (action (run node %{dep:test_browser_ego_upload.cjs})))

(rule
 (alias runtest-ego-takeover-js)
 (deps test_browser_ego_takeover.cjs ../lib/browser_ego_takeover.ml)
 (action (run node %{dep:test_browser_ego_takeover.cjs})))

(rule
 (alias runtest-test_browser_ego_native_input)
 (deps test_browser_ego_native_input.cjs ../lib/browser_ego_peer.ml)
 (action (run node --test %{dep:test_browser_ego_native_input.cjs})))

(rule
 (alias runtest-test_browser_ego_download_watch)
 (deps test_browser_ego_download_watch.cjs ../lib/browser_ego_peer.ml)
 (action (run node --test %{dep:test_browser_ego_download_watch.cjs})))

(rule
 (alias runtest-test_browser_ego_page_management)
 (deps test_browser_ego_page_management.cjs ../lib/browser_ego_peer.ml)
 (action (run node --test %{dep:test_browser_ego_page_management.cjs})))

(rule
 (alias runtest-test_browser_ego_page_events)
 (deps test_browser_ego_page_events.cjs browser_ego_page_events_source.cjs ../assets/browser/ego-page-events.js)
 (action (run node --test %{dep:test_browser_ego_page_events.cjs})))

(rule
 (alias runtest-test_browser_ego_console)
 (deps test_browser_ego_console.cjs browser_ego_page_events_source.cjs ../assets/browser/ego-page-events.js
  browser_ego_console_source.cjs ../assets/browser/ego-console.js)
 (action (run node --test %{dep:test_browser_ego_console.cjs})))

(rule
 (alias runtest-test_browser_ego_cookie_write)
 (deps test_browser_ego_cookie_write.cjs browser_ego_cookie_write_source.cjs ../assets/browser/ego-cookie-write.js)
 (action (run node --test %{dep:test_browser_ego_cookie_write.cjs})))

(rule
 (alias runtest-test_browser_ego_recovery)
 (deps test_browser_ego_recovery.cjs ../lib/browser_ego_recovery.ml)
 (action (run node --test %{dep:test_browser_ego_recovery.cjs})))

(alias
 (name runtest)
 (deps
  (alias runtest-test_browser_ego_recovery)
  (alias runtest-test_browser_ego_page_events)
  (alias runtest-test_browser_ego_console)
  (alias runtest-test_browser_ego_cookie_write)
  (alias runtest-ego-takeover-js)
  (alias runtest-test_browser_ego_target)
  (alias runtest-test_browser_ego_upload)
  (alias runtest-test_browser_ego_native_input)
  (alias runtest-test_browser_ego_page_management)
  (alias runtest-test_browser_ego_download_watch)
  (alias runtest-ego-takeover-js)))
