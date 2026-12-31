(** The running workspace server owns provider admission for all its clients.
    A workspace without a server samples directly in the CLI process. *)
module Client = Masc.Runtime_sample_client
module Sample = Masc.Runtime_token_sample
module Receipt = Masc.Runtime_sample_receipt
module Remote = Masc_cli_runtime_config_remote

open Result.Syntax

let emit record =
  print_endline (Yojson.Safe.to_string record);
  flush stdout

let failed detail = Log.Runtime.error "runtime-token-sample: %s" detail; 1

let run ~base_path ~port ~config_path ~scenario_path ~runtime_ids ~request_id =
  let input () =
    let* source =
      try Ok (In_channel.with_open_bin scenario_path In_channel.input_all)
      with Sys_error detail -> Error detail in
    let* observation =
      Runtime_model_catalog_boot.load_standalone_config_observation ~runtime_config_path:config_path in
    let* request = Sample.request ~observation ~scenario_source:source ~runtime_ids in
    Ok (observation, request) in
  let result =
    let* id = match request_id with
      | None -> Ok None
      | Some raw -> Result.map Option.some (Receipt.id_of_string raw) in
    Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
      let net = Eio.Stdenv.net env and clock = Eio.Stdenv.clock env in
      Eio_context.set_env env;
      Eio_context.set_switch sw;
      Eio_context.set_net net;
      Eio_context.set_clock clock;
      Eio_context.set_mono_clock (Eio.Stdenv.mono_clock env);
      Masc_http_client.with_scoped_pool ~sw ~env (fun () ->
        let* owner = Remote.find ~clock ~base_path ~port in
        match owner with
        | Remote.Running_server server ->
          let* _, request = input () in
          let request_id = match id with Some id -> id | None -> Receipt.fresh_id () in
          Printf.eprintf "Sample receipt: masc runtime-token-sample-status --base-path %s --port %d %s\n%!"
            (Filename.quote base_path) port (Receipt.id_to_string request_id);
          Remote.sample ~clock server ~request_id ~request ~emit
        | Remote.No_server when Option.is_some id ->
          Error "A sample with a request ID requires its running workspace server."
        | Remote.No_server ->
          let* observation, request = input () in
          let* () = Runtime_account_access.publish_host_tool ~base_path
            ~config_dir:(Env_config_core.masc_config_dir_opt ())
            |> Result.map_error (fun (message, rest) -> String.concat "; " (message :: rest)) in
          let* () = Runtime.init_default_degraded_observation observation in
          Ok (Client.Executed (Sample.run ~sw ~net ~emit (Sample.standalone request)))))) in
  match result with
  | Ok (Client.Executed true) -> 0
  | Ok (Client.Executed false) -> 1
  | Ok (Client.Previously_submitted receipt) -> emit (Receipt.to_json receipt); 3
  | Ok (Client.Interrupted { receipt; reason }) ->
    Printf.eprintf "%s The workspace receipt follows the available output.\n%!" reason;
    emit (Receipt.to_json receipt);
    3
  | Error detail -> failed detail

let status ~base_path ~port ~request_id =
  let result =
    let* id = Receipt.id_of_string request_id in
    Remote.with_client (fun ~clock ->
      let* owner = Remote.find ~clock ~base_path ~port in
      match owner with
      | Remote.Running_server server -> Remote.sample_receipt ~clock server id
      | Remote.No_server -> Error "Reading a sample receipt requires its running workspace server.") in
  match result with
  | Ok receipt -> emit (Receipt.to_json receipt); 0
  | Error detail -> Log.Runtime.error "runtime-token-sample-status: %s" detail; 1

open Cmdliner

let cmd =
  let runtime_ids =
    Arg.(non_empty & opt_all string [] & info [ "runtime" ] ~docv:"RUNTIME_ID"
           ~doc:"Exact runtime ID to sample. Repeat to compare runtimes.")
  in
  let scenario_path =
    Arg.(required & opt (some file) None & info [ "scenario" ] ~docv:"JSON"
           ~doc:"JSON with system_prompt and a nonempty prompts array. Makes live model calls.")
  in
  let request_id =
    Arg.(value & opt (some string) None & info [ "request-id" ] ~docv:"UUIDV7"
           ~doc:"Submit once under this ID to the running workspace server. A repeated submission or a receipt recovered after interruption prints the receipt and exits 3.")
  in
  let run workspace port scenario_path runtime_ids request_id =
    match workspace with
    | Error message -> failed message
    | Ok base_path ->
      run ~base_path ~port ~request_id
        ~config_path:(Config_dir_resolver.runtime_toml_path_for_base_path ~base_path)
        ~scenario_path ~runtime_ids
  in
  Cmd.v (Cmd.info "runtime-token-sample"
           ~doc:"Record configured Agent Core conversation usage as JSONL. A running workspace server shares its provider permits across clients. Without a server, this process owns its permits.")
    Term.(const run $ Masc_cli_workspace.chosen_base_path $ Masc_cli_workspace.port $ scenario_path $ runtime_ids $ request_id)

let status_cmd =
  let request_id = Arg.(required & pos 0 (some string) None & info [] ~docv:"UUIDV7"
    ~doc:"Request ID printed by the original hosted sample.") in
  let run base_path port request_id = status ~base_path ~port ~request_id in
  Cmd.v (Cmd.info "runtime-token-sample-status"
           ~doc:"Read a hosted sample receipt and its last recorded state without contacting a provider.")
    Term.(const run $ Masc_cli_workspace.base_path $ Masc_cli_workspace.port $ request_id)
