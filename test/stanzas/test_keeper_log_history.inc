(test
 (name test_keeper_log_history)
 (modules test_keeper_log_history)
 (libraries alcotest masc.fs_compat masc.keeper_log_history masc.storage_locking
  threads.posix unix))
