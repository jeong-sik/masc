; lib/signal_triggers codecs (Wake-on-LAN, OSC, UDP, call, port knock, MIDI,
; cron) against the Python bridge's own output
; (fixtures/signal_triggers/README.md names the commit).
(test
 (name test_signal_triggers_codecs)
 (modules test_signal_triggers_codecs)
 (deps
  (glob_files fixtures/signal_triggers/*.json))
 (libraries alcotest masc.signal_pulse_laws masc.signal_triggers unix yojson))
