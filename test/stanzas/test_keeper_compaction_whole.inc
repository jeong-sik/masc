; A compaction producer that cut a turn's list commits over the whole
; history's list: the messages before a tail's base, then the list, with the
; eviction renamed by message number.

(test
 (name test_keeper_compaction_whole)
 (modules test_keeper_compaction_whole)
 (libraries masc_test_deps))
