; lib/signal_triggers OS readers and diffs (devices, Wi-Fi, files, git,
; processes, power, http_poll) against the Python bridge's own output
; (fixtures/signal_triggers/README.md names the commit).
(test
 (name test_signal_triggers_os)
 (modules test_signal_triggers_os test_signal_triggers_fs)
 (deps
  (glob_files fixtures/signal_triggers/*.json))
 (libraries alcotest masc.signal_triggers yojson))
