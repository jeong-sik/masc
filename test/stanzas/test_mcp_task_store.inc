(test
 (name test_mcp_task_store)
 (modules test_mcp_task_store)
 (libraries alcotest unix yojson eio eio_main masc.fs_compat masc.masc_process
  masc.mcp_transport_protocol masc))
