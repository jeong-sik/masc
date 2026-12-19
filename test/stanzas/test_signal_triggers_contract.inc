; What lib/signal_triggers sends, checked by the masc server's own webhook
; check (Lane_webhook_wire.authenticate_http) for every protocol.
(test
 (name test_signal_triggers_contract)
 (modules test_signal_triggers_contract)
 (libraries masc_test_deps masc.signal_triggers))
