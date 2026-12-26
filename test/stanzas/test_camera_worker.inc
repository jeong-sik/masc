(test
 (name test_camera_worker)
 (modules test_camera_worker)
 (deps ../addons/camera/lane.toml)
 (libraries alcotest cohttp-eio digestif eio eio.unix eio_main http masc.addon_worker
  masc.camera_worker masc.webhook_protocol mcp_protocol mcp_protocol.eio mtime otoml unix yojson))
