; lib/signal_triggers against the Python bridge's own output
; (fixtures/signal_triggers/README.md names the commit).
(test
 (name test_signal_triggers_wire)
 (modules test_signal_triggers_wire)
 (deps
  (glob_files fixtures/signal_triggers/*.json))
 (libraries alcotest masc.signal_triggers yojson))
