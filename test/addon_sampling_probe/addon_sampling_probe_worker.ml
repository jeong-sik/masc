let () =
  let max_message_bytes = ref 0 in
  Arg.parse [ "--max-message-bytes", Arg.Set_int max_message_bytes,
              "The manifest's max_reply_bytes: the longest line the host sends" ]
    (fun argument -> raise (Arg.Bad ("unexpected argument: " ^ argument)))
    "addon-sampling-probe-worker --max-message-bytes N";
  if !max_message_bytes <= 0 then (prerr_endline "--max-message-bytes must be positive"; exit 2);
  Eio_main.run (fun env ->
    Addon_worker.run (Addon_sampling_probe.server ()) ~max_message_bytes:!max_message_bytes
      ~stdin:(Eio.Stdenv.stdin env) ~stdout:(Eio.Stdenv.stdout env))
