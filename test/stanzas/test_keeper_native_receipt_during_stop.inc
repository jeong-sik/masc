; Stops the Owner inventory while a real Core execution waits on its provider,
; then checks the native call the stopped Owner holds and what the next process finds.
(test
 (name test_keeper_native_receipt_during_stop)
 (modules test_keeper_native_receipt_during_stop)
 (libraries masc_test_deps exact_output_fixture eio_main unix masc.keeper_checkpoint_ref masc.agent_core.llm_provider))
