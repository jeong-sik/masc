; keeper_identity_attach_answer: reading the server's answer to an attach
; request from the masc identity attach command

(test
 (name test_keeper_identity_attach_answer)
 (modules test_keeper_identity_attach_answer)
 (libraries alcotest yojson masc))
