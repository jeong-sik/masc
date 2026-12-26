; Where people are signed in and with which tokens (RFC
; a-person-sees-and-ends-where-they-are-signed-in, section 3) over the accounts
; of the shared fixture, on real files: a person lists and ends their own, an
; Admin lists what acts and ends anybody's, and what a request that ends several
; answers when the log stops half way. No network. There is no (action ...)
; field, so the targeted CI runner builds the executable before the suite starts
; and only the run is under the timeout.

(test
 (name test_login_session_routes)
 (modules test_login_session_routes)
 (libraries masc_test_deps ptime))
