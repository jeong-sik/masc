; A pending wake has the Sample & Hold key and clears on the first turn of
; any Keeper it woke, on a lost wake and at boot (patchbay stages RFC 7.14).
(test
 (name test_patchbay_pending_wake)
 (modules test_patchbay_pending_wake)
 (libraries alcotest yojson masc.patchbay masc.patchbay_stage))
