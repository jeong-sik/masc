(** The running workspace server owns provider admission for all its clients.
    A workspace without a server samples directly in the CLI process. *)
module Client = Masc.Runtime_sample_client
module Sample = Masc.Runtime_token_sample
module Receipt = Masc.Runtime_sample_receipt
module Remote = Masc_cli_runtime_config_remote

let ( let* ) = Result.bind

let emit record =
  print_endline (Yojson.Safe.to_string record);
  flush stdout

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
          let* _ = Runtime.init_default_degraded_observation observation
            |> Result.map_error Runtime.strict_init_error_to_string in
          Ok (Client.Executed (Sample.run ~sw ~net ~emit (Sample.standalone request)))))) in
  match result with
  | Ok (Client.Executed true) -> 0
  | Ok (Client.Executed false) -> 1
  | Ok (Client.Previously_submitted receipt) -> emit (Receipt.to_json receipt); 3
  | Ok (Client.Interrupted { receipt; reason }) ->
    Printf.eprintf "%s The workspace receipt follows the available output.\n%!" reason;
    emit (Receipt.to_json receipt);
    3
  | Error detail -> Log.Runtime.error "runtime-token-sample: %s" detail; 1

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
