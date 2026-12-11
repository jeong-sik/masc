let () =
  let base_path = ref None and max_reply_bytes = ref None in
  Arg.parse ["--base-path", Arg.String (fun path -> base_path := Some path),
    "Worker-owned persistent workspace root";
    "--max-reply-bytes", Arg.Int (fun bytes -> max_reply_bytes := Some bytes),
    "The host's limit on one reply line (the manifest's {max_reply_bytes})"]
    (fun _ -> raise (Arg.Bad "unexpected positional argument"))
    "masc-msx-addon-worker --base-path /state --max-reply-bytes N";
  let base_path = match !base_path with
    | Some path when not (Filename.is_relative path) -> path
    | _ -> raise (Arg.Bad "--base-path must name an absolute worker-owned directory") in
  let max_reply_bytes = match !max_reply_bytes with
    | Some bytes when bytes > 0 -> bytes
    | _ -> raise (Arg.Bad "--max-reply-bytes must name the host's positive reply limit") in
  (* The boundary logs the raise site of an escaped exception; without this the
     backtrace is empty. *)
  Printexc.record_backtrace true;
  Eio_main.run (fun env ->
    Msx_lane.install_activity_observer (Some (fun () -> Machine_configuration.Enabled));
    Fun.protect ~finally:(fun () -> Msx_lane.install_activity_observer None) (fun () ->
      Mcp_protocol_eio.Server.run (Msx_addon_worker.create ~base_path ~max_reply_bytes ())
        ~stdin:(Eio.Stdenv.stdin env) ~stdout:(Eio.Stdenv.stdout env)
        ~clock:(Eio.Stdenv.clock env) ()))
