let () =
  let base_path = ref None and max_reply_bytes = ref None and max_saved_slots = ref None in
  Arg.parse ["--base-path", Arg.String (fun path -> base_path := Some path),
    "Worker-owned persistent workspace root";
    "--max-reply-bytes", Arg.Int (fun bytes -> max_reply_bytes := Some bytes),
    "The host's limit on one reply line (the manifest's {max_reply_bytes})";
    "--max-saved-slots", Arg.Int (fun count -> max_saved_slots := Some count),
    "The most slots a save keeps under names a caller chose"]
    (fun _ -> raise (Arg.Bad "unexpected positional argument"))
    "masc-msx-addon-worker --base-path /state --max-reply-bytes N --max-saved-slots N";
  let base_path = match !base_path with
    | Some path when not (Filename.is_relative path) -> path
    | _ -> raise (Arg.Bad "--base-path must name an absolute worker-owned directory") in
  let max_reply_bytes = match !max_reply_bytes with
    | Some bytes when bytes > 0 -> bytes
    | _ -> raise (Arg.Bad "--max-reply-bytes must name the host's positive reply limit") in
  let slot_cap = match Option.map Machine_checkpoint.slot_cap_of_int !max_saved_slots with
    | Some (Ok cap) -> cap
    | Some (Error message) -> raise (Arg.Bad ("--max-saved-slots: " ^ message))
    | None -> raise (Arg.Bad "--max-saved-slots must name how many named slots the worker keeps") in
  (* The boundary logs the raise site of an escaped exception; without this the
     backtrace is empty. *)
  Printexc.record_backtrace true;
  (* A player waits for the machine at every press, so this process gets the
     server's priority. Before any thread: only threads started after this get
     it. *)
  Server_thread_priority.log_outcome (Server_thread_priority.raise_all ());
  Eio_main.run (fun env ->
    Msx_lane.install_activity_observer (Some (fun () -> Machine_configuration.Enabled));
    Fun.protect ~finally:(fun () -> Msx_lane.install_activity_observer None) (fun () ->
      Mcp_protocol_eio.Server.run (Msx_addon_worker.create ~base_path ~max_reply_bytes ~slot_cap ())
        ~stdin:(Eio.Stdenv.stdin env) ~stdout:(Eio.Stdenv.stdout env)
        ~clock:(Eio.Stdenv.clock env) ()))
