; The shared source of an account server: what config.json names, what a boot
; refuses, and what the server sends a stub installation on loopback.
;
; There is no (action ...) field, so the targeted CI runner builds the
; executable before the suite starts and only the run is under the timeout.

(test
 (name test_shared_source)
 (modules test_shared_source)
 (libraries masc_test_deps shared_origin_stub yojson httpun eio eio_main))
