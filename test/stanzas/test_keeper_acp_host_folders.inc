; A Keeper turn on an ACP host whose agent is a mock, pooled and not: the
; folder made for a Native_none host goes with it, the Keeper's eviction names
; one that stays, and a Native_read host's Keeper folder stays. Real child
; processes, temporary folders and the local MCP bridge on loopback.

(test
 (name test_keeper_acp_host_folders)
 (modules test_keeper_acp_host_folders)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries masc masc_test_deps))
