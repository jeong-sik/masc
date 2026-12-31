; The sandbox profile these fixtures declare is incidental: the suite measures
; owner actor/delegate operation semantics, not sandbox isolation.
;
; MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED=false: since the fixtures declare
; docker, boot runs the Docker preflight, which checks the daemon and the
; masc-keeper-sandbox image. The release evidence job builds neither, so the
; boot failed there for a reason this suite does not measure. The switch skips
; the preflight outright (keeper_sandbox_runtime.docker_preflight returns None),
; leaving the owner semantics under test untouched.
(test
 (name test_keeper_owner)
 (modules
   test_keeper_owner
   test_keeper_owner_commands
   test_keeper_owner_fixture
   test_keeper_owner_inventory
   test_keeper_owner_recovery
   test_keeper_owner_restarts
   test_keeper_owner_retries
   test_keeper_owner_slot
   test_keeper_owner_stops
   test_keeper_owner_submissions
   test_keeper_owner_waits)
 (deps (source_tree %{workspace_root}/config/prompts))
 (action
  (setenv MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED false (run %{test})))
 (libraries uri masc_test_deps masc.patchbay masc.keeper_runtime masc.keeper_chat_operations masc.keeper_execution_scope masc.keeper_registry masc.keeper_checkpoint_ref masc.agent_core.llm_provider eio.mock))
