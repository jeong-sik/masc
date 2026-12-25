; agent_core spans in MASC's OpenTelemetry export.

(test
 (name test_agent_core_tracer)
 (modules test_agent_core_tracer)
 (libraries
  alcotest
  eio
  eio_main
  masc.agent_core
  masc.config
  masc.otel_spans
  masc.runtime
  opentelemetry))
