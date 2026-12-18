; keeper_identity_attach_answer: the one definition of the server's answer to an
; attach request, written by the server and read by masc identity attach

(test
 (name test_keeper_identity_attach_answer)
 (modules test_keeper_identity_attach_answer)
 (libraries alcotest yojson masc.keeper_identity))
