(** The running workspace server owns provider admission for all its clients.
    A workspace without a server samples directly in the CLI process. *)
module Sample = Masc.Runtime_token_sample
module Remote = Masc_cli_runtime_config_remote

let ( let* ) = Result.bind

let emit record =
  print_endline (Yojson.Safe.to_string record);
  flush stdout

let run ~base_path ~port ~config_path ~scenario_path ~runtime_ids =
  let result =
    let* source =
      try Ok (In_channel.with_open_bin scenario_path In_channel.input_all)
      with Sys_error detail -> Error detail in
    let* observation =
      Runtime_model_catalog_boot.load_standalone_config_observation ~runtime_config_path:config_path in
    let* request = Sample.request ~observation ~scenario_source:source ~runtime_ids in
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
        | Remote.Running_server server -> Remote.sample ~clock server ~request ~emit
        | Remote.No_server ->
          let* () = Runtime_account_access.publish_host_tool ~base_path
            ~config_dir:(Env_config_core.masc_config_dir_opt ())
            |> Result.map_error (fun (message, rest) -> String.concat "; " (message :: rest)) in
          let* _ = Runtime.init_default_degraded_observation observation
            |> Result.map_error Runtime.strict_init_error_to_string in
          Ok (Sample.run ~sw ~net ~emit ~owner:(Standalone observation.source_revision) request)))) in
  match result with
  | Ok true -> 0
  | Ok false -> 1
  | Error detail -> Log.Runtime.error "runtime-token-sample: %s" detail; 1
