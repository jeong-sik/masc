(* See the interface. *)

open Cmdliner

module Keeper_microvm_backend = Masc.Keeper_microvm_backend

let ensure_local_operator_login ~base_path ~port =
  Masc_cli_owner_upgrade.with_http (fun _sw clock ->
    Masc_cli_owner_upgrade.ensure_local_operator_login ~clock ~base_path ~port)

(* Every step in one run, without the screens. *)
let run_every_step base_path port ~open_browser ~models_later sandbox =
  Masc_cli_setup.run_with_selection ~base_path ~port ~open_browser ~sandbox
    (* A person running setup on a terminal makes the workspace the default for
       later commands; a scripted setup does not change the machine's
       default. *)
    ~initialize:(fun () ->
      Masc_cli_init.init_for_setup ~base_path ~record_default:(Masc_cli_workspace.stdio_is_a_terminal ()))
    ~models:
      (if models_later then Masc_cli_setup.Connected_later
       else Masc_cli_setup.Asked (fun () -> Masc_cli_models.last_check ~base_path ~port))
    ~prepare_image:(fun ~backend ~config_root ->
      Masc_cli_sandbox_image.sandbox_image_ensure_exit ~config_root
        ~settings:(fun () -> Masc_cli_workspace.apply_settings (Some base_path))
        (Masc.Sandbox_readiness.microvm_backend backend))
    ~login:(fun () -> ensure_local_operator_login ~base_path ~port)
    ~load_models:(fun ~config_root -> Masc_cli_models.load_saved ~config_root ~base_path ~port)
    ~open_page:(fun page -> Masc_cli_dashboard.run ~base_path ~port ~page)

(* The sandbox backend setup checks and prepares the base image for, from its
   two flags. cmdliner cannot fail a flag on the value of another, so the
   pairing is checked here: a backend only means something under microvm,
   and a microvm profile names its backend, since setup does not choose one
   on the operator's behalf (the catalog rows' setup_args name it). *)
let sandbox_selection sandbox_profile microvm_backend =
  let module Sandbox = Masc.Sandbox_readiness in
  let microvm_backends = String.concat ", " Keeper_microvm_backend.valid_strings in
  let no_backend_flag = "--microvm-backend requires --sandbox-profile microvm" in
  match sandbox_profile, microvm_backend with
  | None, None -> `Ok None
  | None, Some _ -> `Error (false, no_backend_flag)
  | Some profile, backend ->
    (match Keeper_sandbox_config.sandbox_profile_of_string profile, backend with
     | None, (None | Some _) ->
       `Error
         (false,
          Printf.sprintf "--sandbox-profile takes one of: %s"
            (String.concat ", " Keeper_sandbox_config.valid_sandbox_profile_strings))
     | Some Keeper_sandbox_config.Micro_vm, None ->
       `Error
         (false,
          Printf.sprintf "--sandbox-profile microvm needs --microvm-backend: %s" microvm_backends)
     | Some Keeper_sandbox_config.Micro_vm, Some raw ->
       (match Keeper_microvm_backend.of_string raw with
        | None ->
          `Error (false, Printf.sprintf "--microvm-backend takes one of: %s" microvm_backends)
        | Some backend -> `Ok (Some (Sandbox.of_microvm backend)))
     | Some Keeper_sandbox_config.Docker, None -> `Ok (Some Sandbox.Docker)
     | Some Keeper_sandbox_config.Remote_ssh, None -> `Ok (Some Sandbox.Remote_ssh)
     | Some (Keeper_sandbox_config.Docker | Keeper_sandbox_config.Remote_ssh), Some _ ->
       `Error (false, no_backend_flag))

let cmd =
  let no_browser = Arg.(value & flag & info ["no-browser"]
    ~doc:"Leave the browser closed at the end and print the command that opens the dashboard.") in
  let models_later = Arg.(value & flag & info ["models-later"]
    ~doc:"Ask no model. Setup prepares the rest and opens the Models screen, where you connect one.") in
  let connect =
    Arg.(value & opt (some string) None & info ["connect"] ~docv:"SERVICE"
      ~doc:"Connect this model service with the login or key this computer has, ask it one \
            short question, and stop. No screen opens. $(b,masc models found) prints the \
            services.")
  in
  let sandbox_profile =
    let doc =
      Printf.sprintf
        "Check the sandbox on this computer and prepare its base image (%s). \
         Import and promote a Firecracker image before setup. Each Keeper names its \
         sandbox at creation. Omit this option to skip sandbox setup."
        (String.concat ", " Keeper_sandbox_config.valid_sandbox_profile_strings)
    in
    Arg.(value & opt (some string) None & info [ "sandbox-profile" ] ~docv:"PROFILE" ~doc)
  in
  let microvm_backend =
    let doc =
      Printf.sprintf
        "MicroVM runtime (%s), required with --sandbox-profile microvm."
        (String.concat ", " Keeper_microvm_backend.valid_strings)
    in
    Arg.(value & opt (some string) None & info [ "microvm-backend" ] ~docv:"BACKEND" ~doc)
  in
  let workspace_pool =
    let open Masc_cli_workspace_pool in
    let modes = [ "auto", Auto; "firecracker", Firecracker; "off", Off; "status", Status ] in
    let doc = "Prepare a Firecracker pool on a Mac with nested virtualization and Lima 2. \
               auto preserves a disabled or operator-configured pool. firecracker enables the \
               managed pool. off keeps existing workspaces. status shows the default without \
               starting a guest. Runs only this setup step." in
    Arg.(value & opt (some (enum modes)) None & info ["workspace-pool"] ~docv:"MODE" ~doc)
  in
  let run base_path requested_port no_browser models_later connect sandbox_profile microvm_backend pool =
    if Option.is_some pool &&
       (Option.is_some connect || models_later || Option.is_some sandbox_profile || Option.is_some microvm_backend)
    then `Error (false, "--workspace-pool runs separately from model and native sandbox setup")
    else
    match connect, sandbox_selection sandbox_profile microvm_backend with
    | (Some _ | None), (`Error _ as error) -> error
    | Some _, `Ok (Some _) ->
      `Error (false, "--connect stops after the model: prepare the sandbox with another masc setup")
    | Some _, `Ok None when models_later ->
      `Error (false, "--connect connects a model now: leave --models-later out")
    | (Some _ | None), `Ok sandbox ->
      if Option.is_none pool && Option.is_none connect && not no_browser && not models_later && Option.is_none sandbox
         && Masc_cli_workspace.stdio_is_a_terminal ()
      then
        `Ok (Masc_cli_onboarding.run ~base_path ~port:requested_port (Journey Choose_workspace))
      else
        (* Read before anything is made here: a new folder is named by
           --base-path, so a first install goes on. *)
        let asks_accounts = Option.is_none pool && not models_later in
        match Workspace_root.resolve_current ~flag:base_path with
        | Ok workspace
          when asks_accounts
               && Workspace_root.choice_of workspace = Workspace_root.Current_directory_only ->
          prerr_endline (Workspace_root.unchosen_message workspace);
          `Ok 1
        | Ok workspace | Error (Workspace_root.Not_created workspace) ->
          Workspace_root.adopt workspace;
          let path = workspace.Workspace_root.root in
          (match Masc_cli_workspace.resolve_connection_port (Some path) requested_port, pool, connect with
           | Ok port, Some mode, _ ->
             `Ok (Masc_cli_workspace_pool.run ~base_path:path ~port:(Workspace_connection.to_int port) mode)
           | Ok port, None, None ->
             `Ok (run_every_step path (Workspace_connection.to_int port)
                    ~open_browser:(not no_browser) ~models_later sandbox)
           | Ok port, None, Some service ->
             `Ok (Masc_cli_onboarding.run ~base_path:(Some path)
                    ~port:(Some (Workspace_connection.to_int port)) (Connect service))
           | Error error, _, _ -> `Error (false, Workspace_connection.error_message error))
        | Error (Workspace_root.No_workspace _ | Workspace_root.Unanchored _ as error) ->
          `Error (false, Workspace_root.error_message error
                         ^ "\nOr run masc setup in a terminal to choose one.")
  in
  Cmd.v
    (Cmd.info "setup"
       ~doc:"Verify the workspace's model, prepare a sandbox image when asked, and open the dashboard.")
    Term.(ret (const run $ Masc_cli_workspace.requested_base_path $ Masc_cli_workspace.port_argument $ no_browser $ models_later $ connect $ sandbox_profile
               $ microvm_backend $ workspace_pool))

let preflight_cmd =
  let info = Cmd.info "setup-preflight"
    ~doc:"Read existing Keeper and Goal state without initialization or writes." in
  Cmd.v info Term.(const Masc_cli_setup.preflight_cmd_exit $ Masc_cli_workspace.base_path_or_new)

let server_cmd =
  let inspect base_path port = Masc_cli_owner_upgrade.inspect ~base_path ~port in
  Cmd.v (Cmd.info "setup-server" ~doc:"Inspect this setup port and offer an unused port without changing any server.")
    Term.(const inspect $ Masc_cli_workspace.base_path_or_new $ Masc_cli_workspace.port)

let stop_owner_cmd =
  let expected_version = Arg.(required & opt (some string) None & info ["expected-version"] ~docv:"VERSION") in
  let stop base_path port expected_version =
    Masc_cli_owner_upgrade.stop ~base_path ~port ~expected_version
  in
  Cmd.v (Cmd.info "setup-stop-previous-owner" ~doc:"Gracefully stop the authenticated owner selected for workspace upgrade.")
    Term.(const stop $ Masc_cli_workspace.base_path $ Masc_cli_workspace.port $ expected_version)
