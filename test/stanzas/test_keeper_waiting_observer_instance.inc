(test
 (name test_keeper_waiting_observer_instance)
 (modules test_keeper_waiting_observer_instance)
 (libraries masc masc_test_deps masc.server masc.fs_compat
   alcotest bigstringaf eio eio_main httpun unix))
