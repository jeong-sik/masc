(test
 (name test_browser_native_workflow)
 (modules test_browser_native_workflow)
 (libraries masc masc.browser_lane alcotest yojson unix)
 (deps test_browser_ego_workflow_window.cjs ../assets/browser/ego-snapshot.js
  ../assets/browser/ego-type-window.js ../assets/browser/ego-workflow.js ../assets/browser/ego-native-error.js
  ../assets/browser/ego-page-watch.js browser_ego_page_events_source.cjs ../assets/browser/ego-page-events.js))

(rule
 (alias runtest-test_browser_ego_workflow)
 (deps test_browser_ego_workflow.cjs ../assets/browser/ego-snapshot.js ../assets/browser/ego-workflow.js ../assets/browser/ego-native-error.js
  ../assets/browser/ego-page-watch.js browser_ego_page_events_source.cjs ../assets/browser/ego-page-events.js)
 (action (run node %{dep:test_browser_ego_workflow.cjs})))

(alias
 (name runtest)
 (deps (alias runtest-test_browser_ego_workflow)))

(rule
 (alias runtest-test_browser_ego_popup)
 (deps test_browser_ego_popup.cjs ../assets/browser/ego-snapshot.js ../assets/browser/ego-workflow.js ../assets/browser/ego-native-error.js)
 (action (run node %{dep:test_browser_ego_popup.cjs})))

(alias
 (name runtest)
 (deps (alias runtest-test_browser_ego_popup)))

(test
 (name test_browser_ego_native_window)
 (modules test_browser_ego_native_window)
 (libraries masc alcotest yojson))

(test
 (name test_browser_ego_raw_type)
 (modules test_browser_ego_raw_type)
 (libraries masc alcotest yojson unix str)
 (deps test_browser_ego_raw_type.cjs browser_ego_page_events_source.cjs
       ../assets/browser/ego-page-events.js ../assets/browser/ego-type-window.js))
