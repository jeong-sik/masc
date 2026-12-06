; Delegated Runtime grant HTTP routes, Authz_state high-water revocation
; intents, Keeper assignment, and Authz_keeper_turn end-to-end execution
; against a real writer zone (RFC #57350 L5). No network.
; There is no (action ...) field, so the targeted CI runner builds the
; executable before the suite starts and only the run is under the timeout.

(test
 (name test_login_runtime_grant_routes)
 (modules test_login_runtime_grant_routes)
 (libraries masc_test_deps ptime))
