(test
 (name test_browser_interaction)
 (modules test_browser_interaction)
 (libraries masc masc.browser_lane masc.string_util alcotest yojson))

(rule
 (alias runtest-test_browser_scene_resource)
 (deps test_browser_scene_resource.cjs
       ../assets/browser/scene.js)
 (action (run node %{dep:test_browser_scene_resource.cjs})))

(alias
 (name runtest)
 (deps (alias runtest-test_browser_scene_resource)))
