(test
 (name test_keeper_rest_surface)
 (modules test_keeper_rest_surface)
 ;; The suite reads the [rest] table through the declaration loader, so it
 ;; needs the library that holds the loader and Alcotest, nothing more.
 (libraries alcotest masc.keeper_identity))
