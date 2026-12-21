; Discord_rest_client pure-helper tests.
; Same minimal-deps stanza as test_discord_gateway_state to stay
; insulated from main breakage in the masc_test_deps superset.
(test
 (name test_discord_rest_client)
 (modules test_discord_rest_client)
 (libraries alcotest eio eio_main yojson masc.config masc.http_client masc.masc_core masc.gate masc.string_util))
