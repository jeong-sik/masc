(test
 (name test_dated_jsonl_kept_days)
 (modules test_dated_jsonl_kept_days)
 (libraries alcotest masc masc.dated_jsonl_kept_days
  masc.storage_locking masc_test_deps threads.posix unix))
