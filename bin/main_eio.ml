(** The [masc] command line. Each command is written in the module that does its
    work; this file lists them. *)

open Cmdliner

let cmd =
  let doc =
    "MASC workspace: the fleet TUI on a terminal, the MCP server everywhere else"
  in
  Cmd.group
    ~default:Masc_cli_start.front_door
    (Cmd.info "masc" ~version:Build_version.current ~doc)
    [ Masc_cli_init.init_cmd
    ; Masc_cli_keeper_files.cmd
    ; Masc_cli_storage.cmd
    ; Masc_cli_inspect_file.cmd
    ; Masc_cli_checkpoint_inspect.cmd
    ; Masc_cli_fork_inspect.cmd
    ; Masc_cli_init.skills_refresh_cmd
    ; Masc_cli_start.cmd
    ; Masc_cli_start.schema_observe_cmd
    ; Masc_cli_login.login_cmd
    ; Masc_cli_login.mcp_config_cmd
    ; Masc_cli_runtime_sample.cmd
    ; Masc_cli_runtime_sample.status_cmd
    ; Masc_cli_runtime_verify.cmd
    ; Masc_cli_voice.voice_verify_cmd
    ; Masc_cli_voice.voice_render_cmd
    ; Masc_cli_voice.voice_transcribe_cmd
    ; Masc_cli_browser_lane_setup.cmd
    ; Masc_cli_document_renderer_setup.cmd
    ; Masc_cli_carried_addon_setup.cmd
    ; Masc_cli_voice.voice_local_setup_cmd
    ; Masc_cli_web_search_setup.cmd
    ; Masc_cli_config_set.cmd
    ; Masc_cli_account_login.cmd
    ; Masc_cli_runtime_serving_context.cmd
    ; Masc_cli_models.cmd
    ; Masc_cli_schedule_prune.cmd
    ; Masc_cli_keeper_create_cmd.cmd
    ; Masc_cli_keeper_github.cmd
    ; Masc_cli_identity.cmd
    ; Masc_cli_sandbox_image.sandbox_image_cmd
    ; Masc_cli_sandbox_host.install_apple_verified_cmd
    ; Masc_cli_sandbox_host.install_docker_verified_cmd
    ; Masc_cli_docker_session.account_access_cmd
    ; Masc_cli_docker_session.session_resume_cmd
    ; Masc_cli_workspace.connection_cmd
    ; Masc_cli_prerequisites.cmd
    ; Masc_cli_setup_cmd.cmd
    ; Masc_cli_setup_cmd.preflight_cmd
    ; Masc_cli_setup_cmd.server_cmd
    ; Masc_cli_setup_cmd.stop_owner_cmd
    ; Masc_cli_restart.cmd
    ; Masc_cli_stop.cmd
    ; Masc_cli_dashboard.cmd
    ; Masc_cli_doctor.cmd
    ; Masc_cli_sandbox_host.catalog_cmd
    ; Masc_cli_client_path.cmd
    ; Masc_cli_auth.cmd
    ; Masc_cli_build_commit.cmd
    ]

let () =
  match Server_keeper_process_command.of_argv Sys.argv with
  (* One of many processes on the host, so its heap keeps the runtime's size. *)
  | Some { base_path; keeper_name } ->
    exit
      (Eio_main.run (fun env -> Server_keeper_process_child.run ~env ~base_path ~keeper_name))
  | None ->
    Minor_heap.apply Minor_heap.Tuned;
    exit (Cmd.eval' cmd)
