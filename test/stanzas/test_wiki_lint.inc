; Wiki lint rules, link graph, sources section and the log parser: pure
; functions

(test
 (name test_wiki_lint)
 (modules test_wiki_lint)
 (libraries masc masc.agent_core.digest alcotest unix yojson masc.fs_compat file_cache_fixture))
