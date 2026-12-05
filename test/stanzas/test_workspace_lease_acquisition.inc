; The retry schedule of a polled lease and how fibers of one process wait for
; it behind one another, on a lease the test holds in a variable.

(test
 (name test_workspace_lease_acquisition)
 (modules test_workspace_lease_acquisition)
 (libraries masc_test_deps))
