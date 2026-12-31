(* See the interface. *)

open Cmdliner

let default_timeout_s = Runtime_verification_contract.default_timeout_s

(* The command says once that it may ask ({!Masc_cli_models.ready_to_ask}),
   before the first verification. *)
let verify runtime timeout_s =
  Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
    (* macOS TMPDIR sits under the /var -> /private/var symlink, and an
       Antigravity runtime root must be its own realpath. *)
    let private_path = Runtime_process_folder.create ~purpose:"runtime-verify" |> Unix.realpath in
    Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree private_path);
    (* The env and clock a provider request reads are installed inside; the
       verification's own bound is the command's [timeout_s]. *)
    Runtime_verification.verify_as_command ~env ~sw ~private_dir:private_path ~timeout_s
      ~account_request:Runtime_account_access.Operator_call runtime))

let account_access_refused = "A host tool does not start a client on an account of this base path."

let run workspace runtime_id timeout_s =
  let respond report =
    print_endline (Yojson.Safe.to_string (Runtime_verification.report_to_json report));
    Runtime_verification.report_exit_code report
  in
  let unavailable ?detail code message =
    respond (Runtime_verification.Unmeasured { runtime_id; code; message; detail })
  in
  match workspace with
  | Error message -> unavailable "workspace_not_chosen" message
  | Ok _ when not (Float.is_finite timeout_s) || timeout_s <= 0. ->
    unavailable "invalid_timeout" "Verification timeout must be finite and positive."
  | Ok base_path ->
    let config_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
    match Runtime_model_catalog_boot.load_standalone_as_server ~config_path with
    | Error message ->
      unavailable
        ~detail:message
        "invalid_configuration"
        "The workspace runtime configuration could not be loaded."
    | Ok (start : Runtime_config_load.as_server) ->
      match
        List.find_opt
          (fun (runtime : Runtime_instance.t) -> runtime.id = runtime_id)
          start.loaded.runtimes
      with
      | None ->
        unavailable
          ?detail:(Runtime_config_load.goes_past_text start)
          "runtime_not_configured"
          "The requested runtime is not an enabled configured binding."
      | Some runtime ->
        (try
          match Masc_cli_models.ready_to_ask ~base_path with
          | Error reasons ->
            unavailable ~detail:(String.concat "; " reasons) "account_access_refused"
              account_access_refused
          | Ok () ->
            respond (Runtime_verification.Measured (verify runtime timeout_s))
         with Eio.Io _ | Unix.Unix_error _ | Sys_error _ ->
           unavailable "verification_session_failed" "The isolated verification session could not start or finish.")

let cmd =
  let runtime_id = Arg.(required & pos 0 (some string) None & info [] ~docv:"RUNTIME_ID") in
  let timeout = Arg.(value & opt float default_timeout_s & info ["timeout"] ~docv:"SECONDS"
    ~doc:"Deadline for cancellable client admission and model/tool exchange.") in
  Cmd.v (Cmd.info "runtime-verify" ~doc:"Verify the selected model response and a harmless tool-result roundtrip.")
    Term.(const run $ Masc_cli_workspace.chosen_base_path $ runtime_id $ timeout)
