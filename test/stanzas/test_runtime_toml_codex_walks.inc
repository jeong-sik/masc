; [codex_walks] exec_globals: the list a workspace's runtime.toml records,
; and this build's list when the file leaves the key out.

(test
 (name test_runtime_toml_codex_walks)
 (modules test_runtime_toml_codex_walks)
 (libraries alcotest masc.config masc.runtime otoml))
