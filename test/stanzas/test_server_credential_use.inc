; When each credential last worked (RFC
; a-person-sees-and-ends-where-they-are-signed-in 2.4) over the accounts of the
; shared fixture, on real files: which requests count, and what the next
; process reads. No network. There is no (action ...) field, so the targeted CI
; runner builds the executable before the suite starts and only the run is
; under the timeout.

(test
 (name test_server_credential_use)
 (modules test_server_credential_use)
 (libraries masc_test_deps))
