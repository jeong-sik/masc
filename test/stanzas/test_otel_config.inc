; Per-file dune stanza for the OTel settings suite.
; Lives here per test/stanzas/README.md.

(test
 (name test_otel_config)
 (modules test_otel_config)
 (libraries masc.otel_spans masc.config opentelemetry alcotest eio eio_main unix))
