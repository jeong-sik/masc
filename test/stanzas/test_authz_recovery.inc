; A workspace whose authorization log and external store do not agree, on real
; files in a temporary directory: a folder that moved, a backup that came back,
; a store that is lost, and a place whose log is gone. What `masc auth recover`
; and `masc auth forget` leave is read by the boot and opened as a server opens
; it.
;
; There is no (action ...) field, so the targeted CI runner builds the
; executable before the suite starts and only the run is under the timeout.

(test
 (name test_authz_recovery)
 (modules test_authz_recovery)
 (libraries masc_test_deps))
