; A token of each kind this server issues, drawn by the code that issues it,
; put through the check for committed secrets. It runs git and python3 on one
; temporary folder, and uses no network. There is no (action ...) field, so the
; targeted CI runner builds the executable before the suite starts.

(test
 (name test_committed_secret_check)
 (modules test_committed_secret_check)
 (deps ../scripts/ci/check-committed-secrets.py)
 (libraries masc_test_deps unix))
