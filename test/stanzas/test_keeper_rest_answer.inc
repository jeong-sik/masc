; keeper_rest_answer: how the answer to one REST read is read.

(test
 (name test_keeper_rest_answer)
 (modules test_keeper_rest_answer)
 ;; The suite reads made-up responses in the shape the typed HTTP client
 ;; returns them.
 (libraries alcotest masc.keeper_identity masc.http_client))
