let () =
  Eio_main.run (fun env ->
    Addon_worker.run (Addon_sampling_probe.server ())
      ~stdin:(Eio.Stdenv.stdin env) ~stdout:(Eio.Stdenv.stdout env))
