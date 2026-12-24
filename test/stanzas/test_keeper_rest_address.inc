; keeper_rest_address: the address of one REST read, built from a service's
; declaration and a call's arguments.

(test
 (name test_keeper_rest_address)
 (modules test_keeper_rest_address)
 ;; The suite builds addresses from declarations it writes itself, so it
 ;; needs the library that holds the declaration reader and Alcotest.
 (libraries alcotest masc.keeper_identity))
