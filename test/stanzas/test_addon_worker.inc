(test
 (name test_addon_worker)
 (modules test_addon_worker)
 (libraries addon_sampling_probe alcotest eio eio.unix eio_main masc.addon_worker mcp_protocol
  mcp_protocol.eio yojson))
