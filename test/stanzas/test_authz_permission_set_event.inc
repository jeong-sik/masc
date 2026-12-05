; The bodies of the permission set and attachment records: their bytes, how
; they read back, and the bodies that are not one. No files, clock, or network.
; There is no (action ...) field, so the targeted CI runner builds the
; executable before the suite starts and only the run is under the timeout.

(test
 (name test_authz_permission_set_event)
 (modules test_authz_permission_set_event)
 (libraries masc_test_deps))
