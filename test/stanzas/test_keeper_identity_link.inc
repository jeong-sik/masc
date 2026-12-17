; keeper_identity_link: the services a Keeper can attach and the dashboard
; link where a signed-in person attaches one

(test
 (name test_keeper_identity_link)
 (modules test_keeper_identity_link)
 (libraries masc_test_deps masc.keeper_identity masc.tool_types yojson unix))
