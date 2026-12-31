; masc_wiki_create over MCP ends a shared memory for a caller who may read it,
; and writes no page when the authorization state cannot be read.
(test
 (name test_wiki_settles_access)
 (modules test_wiki_settles_access)
 (libraries alcotest masc_test_deps))
