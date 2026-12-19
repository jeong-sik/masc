; lib/signal_triggers stream codecs (WebSocket, MQTT, SSE) and tone
; detector against the Python bridge's own output
; (fixtures/signal_triggers/README.md names the commit).
(test
 (name test_signal_triggers_streams)
 (modules test_signal_triggers_streams test_signal_triggers_tone)
 (deps
  (glob_files fixtures/signal_triggers/*.json))
 (libraries alcotest digestif masc.signal_triggers yojson))
