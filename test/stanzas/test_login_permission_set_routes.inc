; The permission set Admin routes against the writer zone on real files: an
; Admin creates, lists, revises, and deletes permission sets and attaches or
; detaches them on Members, enforcing role/holder invariants and RFC §8 Q4–Q6.
; No network.
;
; There is no (action ...) field, so the targeted CI runner builds the
; executable before the suite starts and only the run is under the timeout.

(test
 (name test_login_permission_set_routes)
 (modules test_login_permission_set_routes)
 (libraries masc_test_deps ptime))
