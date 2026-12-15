(test
 (name test_keeper_fork)
 (modules test_keeper_fork)
 (libraries masc.keeper_fork masc.keeper_scheduling_laws alcotest eio eio_main sqlite3 unix yojson))
