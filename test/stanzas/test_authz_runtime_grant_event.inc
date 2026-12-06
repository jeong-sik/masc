; Pure body round-trip and strict-rejection checks for Runtime_grant and
; Permission_revocation records. No files, clock, or network.
; There is no (action ...) field, so the targeted CI runner builds the
; executable before the suite starts and only the run is under the timeout.

(test
 (name test_authz_runtime_grant_event)
 (modules test_authz_runtime_grant_event)
 (libraries masc_test_deps))
