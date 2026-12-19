; keeper_identity_rest: the REST reads a service's declaration offers, read
; with a key out of the Keeper's own secrets.

(test
 (name test_keeper_identity_rest)
 (modules test_keeper_identity_rest)
 (libraries alcotest str unix yojson eio eio_main eio.mock agent_core masc masc.server
   masc.http_client masc.keeper_identity masc.keeper_runtime masc.tool_types
   masc.masc_eio_context masc.masc_core masc_test_deps))
