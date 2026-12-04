; The HTTP listener's address and connection ceiling read from runtime.toml:
; the order a server binds in without --host, and what the file refuses.
(test
 (name test_transport_listener_settings)
 (modules test_transport_listener_settings)
 (libraries alcotest masc_test_deps unix))
