; A sent wake has the Sample & Hold key. It waits until a turn of a Keeper
; it woke takes it or until it is lost; a restart keeps it (patchbay stages
; RFC 7.14).
(test
 (name test_patchbay_pending_wake)
 (modules test_patchbay_pending_wake)
 (libraries alcotest yojson masc.patchbay masc.patchbay_stage))
