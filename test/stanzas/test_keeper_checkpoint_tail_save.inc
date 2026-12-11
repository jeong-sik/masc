; A Keeper turn that read only the tail of its checkpoint saves it back
; without losing the messages before the tail, or fails and leaves the file.

(test
 (name test_keeper_checkpoint_tail_save)
 (modules test_keeper_checkpoint_tail_save)
 (libraries masc_test_deps))
