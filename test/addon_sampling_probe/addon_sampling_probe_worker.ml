let () =
  Eio_main.run (fun env ->
    Mcp_protocol_eio.Server.run (Addon_sampling_probe.server ())
      ~stdin:(Eio.Stdenv.stdin env) ~stdout:(Eio.Stdenv.stdout env)
      ~clock:(Eio.Stdenv.clock env) ())
