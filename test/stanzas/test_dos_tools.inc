; DOS lane tools — worker handlers and attached Keeper dispatch. The tests
; assemble their own COM program, so CI carries no game image.
(test
 (name test_dos_tools)
 (modules
   test_dos_tools
   test_dos_tools_checkpoints
   test_dos_tools_controller
   test_dos_tools_fixture
   test_dos_tools_inventory
   test_dos_tools_machine)
 ; A pull request that moves only the pinned core runs this suite: the
 ; selector (scripts/ci/pr_targeted_suites.py) reads these paths.
 (deps
  ../masc.opam.locked
  ../scripts/opam-pin-external-deps.sh)
 (libraries masc.embedded_config machine_worker_fixture masc.dos_tools
  masc.machine_configuration masc.machine_action_feed
  alcotest yojson unix mtime masc.agent_core.digest eio_main fs_compat masc masc.dos_lane masc.machine_checkpoint
  ocaml-dos.core-identity ocaml-dos.dosmachine
  masc.masc_core masc.tool_types masc.masc_tool_dispatch masc.tool_schemas
  masc.masc_types masc_test_deps))
