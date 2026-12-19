; The webhook protocol names and the key each reads, shared by the server
; and lib/signal_triggers.
(test
 (name test_webhook_protocol)
 (modules test_webhook_protocol)
 (libraries alcotest base64 masc.webhook_protocol))
