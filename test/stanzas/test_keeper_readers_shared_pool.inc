; RFC keeper-events-reach-their-readers D6: runtime.toml [keeper_readers]
; and who reads an Operator Keeper under it.
(test
 (name test_keeper_readers_shared_pool)
 (modules test_keeper_readers_shared_pool)
 (libraries masc_test_deps masc.fusion_core masc_schedule))
