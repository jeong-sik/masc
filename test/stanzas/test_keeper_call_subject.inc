(test
 (name test_keeper_call_subject)
 (modules test_keeper_call_subject)
 ;; The suite reads the [works_on] tables through the declaration loader, so it
 ;; needs the library that holds the loader and Alcotest, nothing more.
 (libraries alcotest masc.keeper_identity))
