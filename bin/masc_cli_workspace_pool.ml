open Result.Syntax
module Remote = Masc_cli_runtime_config_remote
module Config = Runtime_config_text

type mode = Auto | Firecracker | Off | Status

let receipt text =
  match Yojson.Safe.from_string text with
  | `Assoc fields ->
    (match List.assoc_opt "port" fields with
     | Some (`Int port) when port >= 1024 && port <= 65535 -> Ok port
     | _ -> Error "the worker installer returned no usable SSH port")
  | _ -> Error "invalid worker setup receipt"
  | exception Yojson.Json_error _ -> Error "the worker installer returned no receipt"
;;

let with_command ~base_path ~expected_port ~resume run =
  let* python =
    Masc_cli_onboarding.python (Unix.realpath Sys.executable_name)
    |> Option.to_result ~none:"workspace setup needs Python 3"
  in
  let* source =
    Source_identity.current
    |> Option.map Source_identity.to_string
    |> Option.to_result ~none:"workspace setup needs a build identity"
  in
  let path, out = Filename.open_temp_file ~temp_dir:(Runtime_process_folder.temp_dir ())
      ~perms:0o600 "masc-workspace-" ".pyz" in
  Fun.protect ~finally:(fun () ->
    close_out_noerr out;
    try Sys.remove path with Sys_error _ -> ()) (fun () ->
    output_string out Embedded_workspace_pool.script;
    close_out out;
    run ([ python; "-I"; "-B"; path; "--base-path"; base_path; "--source"; source
         ; "--expected-port"; string_of_int expected_port ]
         @ (if resume then [ "--resume" ] else [])))
;;

(* The terminal entry point runs before entering Eio. *)
let prepare ~base_path ~expected_port =
  with_command ~base_path ~expected_port ~resume:false (fun argv ->
    let argv = Array.of_list argv in
    let channel = Unix.open_process_args_in argv.(0) argv in
    let status = ref None in
    let output = Fun.protect
        ~finally:(fun () -> status := Some (Unix.close_process_in channel))
        (fun () -> In_channel.input_all channel) in
    match !status with
    | Some (Unix.WEXITED 0) -> receipt output
    | Some (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) | None ->
      Error "worker verification did not finish. The sandbox selection was preserved.")
;;

let run_resume ~mgr argv =
  let stdout = Buffer.create 128 in
  let stderr = Buffer.create 256 in
  match Eio.Process.run mgr ~stdin:(Eio.Flow.string_source "")
          ~stdout:(Eio.Flow.buffer_sink stdout) ~stderr:(Eio.Flow.buffer_sink stderr) argv with
  | () -> receipt (Buffer.contents stdout)
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception error ->
    let detail = String.trim (Buffer.contents stderr) in
    Error (if detail = "" then Printexc.to_string error else detail)
;;

let resume_installed ~mgr ~base_path =
  let resume () =
    if not (Sys.file_exists (Filename.concat base_path ".masc/ssh/firecracker/worker.json"))
    then Ok ()
    else
      let* text = Runtime_config_file.load_file_result
          (Config_dir_resolver.runtime_toml_path_for_base_path ~base_path) in
      let* port = Config.managed_workspace_pool_port text in
      match port with
      | None -> Ok ()
      | Some port ->
        Log.Server.info "Resuming the managed Linux workspace worker on port %d" port;
        let* actual = with_command ~base_path ~expected_port:port ~resume:true (run_resume ~mgr) in
        if actual = port then Ok () else Error "unexpected Linux worker port"
  in
  let warn detail = Log.Server.warn "MASC Linux worker did not resume. %s" detail in
  match resume () with
  | Ok () -> ()
  | Error detail -> warn detail
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception error -> warn (Printexc.to_string error)
;;

let publish ~base_path ~port ~runtime_config_path ~expected ~worker_port ~selected =
  let edit = Config.set_workspace_pool ~expected ~port:worker_port ~selected in
  Remote.with_client (fun ~clock ->
    let* target = Remote.find_to_save ~clock ~base_path ~port in
    match target with
    | Running_server server ->
      Remote.save ~clock server ~edit |> Result.map (fun _ -> ())
    | No_server ->
      let* saved = Runtime_config_commit.edit_config_text_if_changed ~runtime_config_path edit in
      match saved with
      | Config_text_unchanged _ -> Ok ()
      | Config_text_committed { durability = Durable; _ } -> Ok ()
      | Config_text_committed { durability = Durability_unconfirmed { detail }; _ } ->
        Error ("pool change is visible, durability unconfirmed. " ^ detail))
;;

let status ~opted_out pool =
  let name, managed =
    match pool with
    | Config.Managed_pool { selected; _ } ->
      (if selected then `String Config.workspace_pool_name else `Null), true
    | Operator_pool name -> `String name, false
    | No_pool -> `Null, false
  in
  let automatic_disabled =
    match pool with
    | Config.No_pool -> opted_out
    | Managed_pool { selected; _ } -> not selected
    | Operator_pool _ -> false
  in
  print_endline (Yojson.Safe.to_string (`Assoc
    [ "default_endpoint", name; "managed", `Bool managed
    ; "automatic_disabled", `Bool automatic_disabled; "guest_checked", `Bool false ]))
;;

let with_selection_lock disabled run =
  match File_lock_eio.with_durable_lock_observed ~lock_path:(disabled ^ ".lock") run with
  | Lock_not_acquired error -> Error (File_lock_eio.durable_lock_error_to_string error)
  | Body_completed { value; release_error } ->
    Option.iter (fun error ->
      prerr_endline (File_lock_eio.durable_lock_error_to_string error)) release_error;
    value
;;

let opt_out_revision path =
  match Fs_compat.load_owned_regular_file_with_snapshot ~single_link:true
          ~owner_uid:(Unix.geteuid ()) ~ownership_root:(Filename.dirname path) path with
  | Ok None -> Ok None
  | Ok (Some marker) when String.equal marker.content "off\n" -> Ok (Some marker.snapshot)
  | Ok (Some _) ->
    Error (Printf.sprintf
      "Unrecognized workspace pool opt-out file %s. Inspect its contents and move it aside before retrying."
      path)
  | Error error -> Error (Fs_compat.owned_regular_file_read_error_to_string error)
;;

let configure ~base_path ~port mode =
  let runtime_config_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  (* Before the first endpoint exists there is no default_for_new_keepers
     field to turn off. Remember the choice without creating a dummy route. *)
  let disabled = Filename.concat base_path ".masc/workspace-pool.disabled" in
  let* initial_opt_out = opt_out_revision disabled in
  let* text = Runtime_config_file.load_file_result runtime_config_path in
  let* expected = Config.workspace_pool text in
  let save = publish ~base_path ~port ~runtime_config_path ~expected in
  let remember_off () = Fs_compat.save_file_atomic_strict disabled "off\n" in
  match mode, expected with
  | Status, _ -> Ok (status ~opted_out:(Option.is_some initial_opt_out) expected)
  | Auto, (No_pool | Managed_pool _) when Option.is_some initial_opt_out ->
    Ok (print_endline "Automatic workspace provisioning is disabled. Use --workspace-pool firecracker to enable it.")
  | Auto, (Operator_pool _ | Managed_pool { selected = false; _ }) ->
    Ok (print_endline "Preserved the configured workspace pool preference.")
  | Firecracker, Operator_pool name ->
    Error ("preserved the operator's default workspace pool " ^ name)
  | Off, _ ->
    with_selection_lock disabled (fun () ->
      (* A concurrent setup may have published the first endpoint before we took the lock. *)
      let* text = Runtime_config_file.load_file_result runtime_config_path in
      let* current = Config.workspace_pool text in
      match current with
      | Operator_pool name -> Error ("preserved the operator's default workspace pool " ^ name)
      | No_pool ->
        let* () = remember_off () in
        Ok (print_endline "Disabled automatic workspace provisioning for this workspace.")
      | Managed_pool { port = worker_port; _ } ->
        let* () = publish ~base_path ~port ~runtime_config_path ~expected:current ~worker_port ~selected:false in
        let* () = remember_off () in
        Ok (print_endline "New Keepers require an explicit sandbox. Existing workspaces are unchanged."))
  | (Auto | Firecracker), (No_pool | Managed_pool _) ->
    let expected_port =
      match expected with Managed_pool pool -> pool.port | No_pool | Operator_pool _ -> 0
    in
    let* worker_port = prepare ~base_path ~expected_port in
    prerr_endline "  Firecracker  Guest check passed. Saving the default for new Keepers.";
    let* () =
      with_selection_lock disabled (fun () ->
        let* current_opt_out = opt_out_revision disabled in
        if not (Option.equal Fs_compat.equal_owned_regular_file_snapshot current_opt_out initial_opt_out) then
          Error (Printf.sprintf
            "workspace pool preference changed during setup. Preserved the selection. The verified Linux worker may still be running. Check %s for its name."
            (Filename.concat base_path ".masc/ssh/firecracker/worker.json"))
        else
          let* () = save ~worker_port ~selected:true in
          if mode = Firecracker && Option.is_some initial_opt_out
          then ignore (Fs_compat.unlink_if_exists disabled : bool);
          Ok ())
    in
    Ok (Printf.printf
      "Verified Firecracker workspace pool %s on port %d.\n\
       New Keepers get an offline guest on demand. Existing Keepers are unchanged.\n\
       Guests stop after 30s idle. The Linux worker stays on.\n%!"
      Config.workspace_pool_name worker_port)
;;

let run ~base_path ~port mode =
  let result =
    try configure ~base_path ~port mode with
    | Sys_error message -> Error message
    | Unix.Unix_error (code, _, _) -> Error (Unix.error_message code)
  in
  match result with
  | Ok () -> 0
  | Error detail -> prerr_endline ("MASC workspace pool: " ^ detail); 1
;;
