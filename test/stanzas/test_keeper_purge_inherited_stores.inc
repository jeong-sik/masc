(test
 (name test_keeper_purge_inherited_stores)
 (modules test_keeper_purge_inherited_stores)
 (libraries
  alcotest
  eio_main
  masc
  masc.keeper_approval
  masc.keeper_identity
  masc_test_deps))
