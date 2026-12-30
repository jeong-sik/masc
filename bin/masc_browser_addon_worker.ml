let () =
  let socket = ref None and incarnation = ref None and bound = ref None and backend = ref None
    and live_ego_command = ref None and live_ego_space = ref None in
  Arg.parse [
    "--backend",Arg.String (fun value -> backend:=Some value),
      "The one browser source this worker serves: " ^ Browser_lane.Backend.expected;
    "--live-ego-command",Arg.String (fun value -> live_ego_command:=Some value),"Serve an ego lite task space with this ego-browser";
    "--live-ego-space",Arg.String (fun value -> live_ego_space:=Some value),"The ego lite Space declaration to serve, a JSON object";
    "--socket",Arg.String (fun value -> socket:=Some value),"Host-selected private Unix socket";
    "--incarnation",Arg.String (fun value -> incarnation:=Some value),"Host-selected worker UUID";
    "--max-message-bytes",Arg.Int (fun value -> bound:=Some value),"Native installation reply bound"]
    (fun _ -> raise (Arg.Bad "unexpected positional argument")) "masc-browser-addon-worker";
  let socket_path,incarnation,max_message_bytes = match !socket,!incarnation,!bound with
    | Some path,Some id,Some bytes -> path,id,bytes
    | _ -> raise (Arg.Bad "--socket, --incarnation and --max-message-bytes are required") in
  let backend = match Option.map Browser_lane.Backend.of_wire !backend with
    | Some (Some backend) -> backend
    | Some None | None -> raise (Arg.Bad ("--backend is required, one of " ^ Browser_lane.Backend.expected)) in
  let ego_space = match !live_ego_space with
    | None -> None
    | Some text ->
      (match Yojson.Safe.from_string text with
       | exception Yojson.Json_error detail -> raise (Arg.Bad ("--live-ego-space is not JSON: " ^ detail))
       | json ->
         (match Browser_configuration.admission_of_json json with
          | Ok admission -> Some admission
          | Error detail -> raise (Arg.Bad ("--live-ego-space " ^ detail)))) in
  let served_ego = match backend,!live_ego_command,ego_space with
    | Browser_lane.Backend.Ego,Some executable,Some admission -> {Browser_configuration.executable;admission}
    | Browser_lane.Backend.Ego,_,_ -> raise (Arg.Bad "the ego source needs --live-ego-command and --live-ego-space") in
  (* The browser that reads upload copies and writes downloads is ego lite. *)
  let transfers = match backend with
    | Browser_lane.Backend.Ego -> true in
  Eio_main.run (fun env ->
    Time_compat.set_clock (Eio.Stdenv.clock env);
    Eio.Switch.run (fun sw ->
    let owner = match Masc.Browser_addon_owner.create ~incarnation with
      | Ok owner -> owner | Error message -> raise (Arg.Bad message) in
    if transfers then (
      let uploads=Eio_unix.run_in_systhread (fun () ->
        Masc.Browser_addon_uploads.create ~directory:(Filename.dirname socket_path)) in
      match Result.bind uploads (Masc.Browser_addon_owner.attach_uploads owner) with
      | Ok () -> () | Error detail -> raise (Arg.Bad detail));
    Eio.Switch.on_release sw (fun () ->
      (* The owned source's scope has joined before this outer release.
         Cancellation may bypass the host's orderly Retire RPC; observe the same
         original backend and transfer cleanup here as well. *)
      match Masc.Browser_addon_owner.dispatch owner
        {Masc.Browser_addon_wire.incarnation;command=Retire} with
      | Receipt -> ()
      | Service_refusal {message;_} -> Printf.eprintf "browser cleanup unconfirmed: %s\n%!" message
      | Snapshot_result _|Download_reply _|Poll_result _|Issue_result _ ->
          Printf.eprintf "browser cleanup returned no settlement receipt\n%!");
    if transfers then (
      let downloads=Eio_unix.run_in_systhread (fun () ->
        Masc.Browser_addon_downloads.create ~directory:(Filename.dirname socket_path)) in
      match Result.bind downloads (Masc.Browser_addon_owner.attach_downloads owner) with
      | Ok () -> () | Error detail -> raise (Arg.Bad detail));
    let revoke () = Masc.Browser_addon_owner.revoke owner in
    Eio.Switch.on_release sw revoke;
    let stopping = Atomic.make false and wake = Eio.Condition.create () in
    (* [Eio_unix.set_signal] after [Sys.signal]: the handler [Sys.signal]
       installs alone can land just before the scheduler blocks on stdin and
       wait for the next input (ocaml/ocaml#13189). *)
    List.iter (fun signal ->
      let stop = Sys.Signal_handle (fun _ ->
        Atomic.set stopping true; Eio.Condition.broadcast wake) in
      let previous = Sys.signal signal stop in
      Eio_unix.set_signal signal stop;
      Eio.Switch.on_release sw (fun () -> Sys.set_signal signal previous)) [Sys.sigint;Sys.sigterm];
    let until_stop () =
      match Eio.Fiber.first
        (fun () -> Mcp_protocol_eio.Server.run (Masc.Browser_addon_service.mcp ~max_reply_bytes:max_message_bytes owner)
          ~stdin:(Eio.Stdenv.stdin env) ~stdout:(Eio.Stdenv.stdout env)
          ~clock:(Eio.Stdenv.clock env) ())
        (fun () -> Eio.Condition.loop_no_mutex wake (fun () ->
          if Atomic.get stopping then Some () else None)) with
      | () -> revoke ()
      | exception exn -> Eio.Cancel.protect revoke; raise exn in
    let serve () = Eio.Fiber.first
      (fun () -> Masc.Browser_addon_service.serve ~net:(Eio.Stdenv.net env) ~owner
        ~socket_path ~max_message_bytes)
      until_stop in
    let directory=Filename.dirname socket_path in
    match backend with
    | Browser_lane.Backend.Ego ->
      Masc.Browser_addon_live_ego.run ~on_lane_ended:(fun () ->
        Atomic.set stopping true; Eio.Condition.broadcast wake)
        ~env ~owner
        ~downloads:(Masc.Browser_addon_downloads.downloads_directory ~directory) served_ego serve))
