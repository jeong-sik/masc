(test
 (name test_otel_runtime_observables)
 (modules test_otel_runtime_observables)
 (libraries masc masc.agent_core masc.agent_core.llm_provider masc.masc_core masc.otel_metrics eio eio_main unix alcotest))
