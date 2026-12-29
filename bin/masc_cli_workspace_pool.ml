open Result.Syntax
module Remote = Masc_cli_runtime_config_remote
module Config = Runtime_config_text

type mode = Auto | Firecracker | Off | Status

module Pool = Managed_workspace_pool

(* The terminal entry point runs before entering Eio. *)
let prepare ~base_path ~expected_port =
  Pool.with_command ~base_path ~expected_port Prepare (fun argv ->
    let argv = Array.of_list argv in
    let channel = Unix.open_process_args_in argv.(0) argv in
    let status = ref None in
    let output = Fun.protect
        ~finally:(fun () -> status := Some (Unix.close_process_in channel))
        (fun () -> In_channel.input_all channel) in
    match !status with
    | Some (Unix.WEXITED 0) -> Pool.receipt output
    | Some (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) | None ->
      Error "worker verification did not finish. The sandbox selection was preserved.")
;;

let run_resume ~mgr argv =
  let stdout = Buffer.create 128 in
  let stderr = Buffer.create 256 in
  match Eio.Process.run mgr ~stdin:(Eio.Flow.string_source "")
          ~stdout:(Eio.Flow.buffer_sink stdout) ~stderr:(Eio.Flow.buffer_sink stderr) argv with
  | () -> Pool.receipt (Buffer.contents stdout)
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
        let* actual = Pool.with_command ~base_path ~expected_port:port Resume (run_resume ~mgr) in
        if actual = port then Ok () else Error "unexpected Linux worker port"
  in
  let warn detail = Log.Server.warn "MASC Linux worker did not resume. %s" detail in
  match resume () with
  | Ok () -> ()
  | Error detail -> warn detail
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception error -> warn (Printexc.to_string error)
;;

let publish ~base_path ~port ~runtime_config_path ~edit =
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

let configure ~base_path ~port mode =
  let runtime_config_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  let* expected = Pool.read ~base_path in
  let publish = publish ~base_path ~port ~runtime_config_path in
  let initial_opt_out = expected.marker in
  match mode, expected.pool with
  | Status, pool -> Ok (status ~opted_out:(Option.is_some initial_opt_out) pool)
  | Auto, (No_pool | Managed_pool _) when Option.is_some initial_opt_out ->
    Ok (print_endline "Automatic workspace provisioning is disabled. Use --workspace-pool firecracker to enable it.")
  | Auto, (Operator_pool _ | Managed_pool { selected = false; _ }) ->
    Ok (print_endline "Preserved the configured workspace pool preference.")
  | Firecracker, Operator_pool name ->
    Error ("preserved the operator's default workspace pool " ^ name)
  | Off, _ ->
    let* () = Pool.disable_current ~base_path ~publish in
    Ok (print_endline "Disabled automatic workspace provisioning. Existing workspaces are unchanged.")
  | (Auto | Firecracker), (No_pool | Managed_pool _) ->
    let* worker_port = prepare ~base_path ~expected_port:(Pool.expected_port expected) in
    prerr_endline "  Firecracker  Guest check passed. Saving the default for new Keepers.";
    let* () = Pool.change ~base_path ~expected ~publish (Enable_verified worker_port) in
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
