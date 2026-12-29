; task-3500, #45119: every hand-maintained list of release executables (Linux
; and local build targets, installer, bundle helper fallback, receipt parser)
; must agree with the manifest, and the manifest must hold every program the
; browser Add-on runs (Native_addon_program names, carried browser package
; commands).
; The deps are the watched sources, so any PR touching one of them re-runs this
; suite in the pull-request gate.
(rule
 (alias runtest-test_release_companion_consistency)
 (deps
  test_release_companion_consistency.py
  ../scripts/release-companions.json
  ../lib/installed_dashboard.ml
  ../scripts/build-linux-release.sh
  ../scripts/install.sh
  ../scripts/install-local-build.sh
  ../scripts/release-dashboard-bundle.py
  ../lib/lane_addon/native_addon_program.ml
  (source_tree ../addons/browser))
 (action
  (run python3 -B %{dep:test_release_companion_consistency.py}
   --manifest %{dep:../scripts/release-companions.json}
   --parser %{dep:../lib/installed_dashboard.ml}
   --linux-build %{dep:../scripts/build-linux-release.sh}
   --installer %{dep:../scripts/install.sh}
   --local-installer %{dep:../scripts/install-local-build.sh}
   --bundle %{dep:../scripts/release-dashboard-bundle.py}
   --native-programs %{dep:../lib/lane_addon/native_addon_program.ml}
   --browser-packages ../addons/browser)))

(alias
 (name runtest)
 (deps (alias runtest-test_release_companion_consistency)))
