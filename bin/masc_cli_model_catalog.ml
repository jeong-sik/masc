open Cmdliner

let wizard_model_client_arg =
  Arg.enum [ "claude-code", Runtime_client_models.Claude_code; "codex", Runtime_client_models.Codex ]

let native_model_rows declarations client =
  let publisher = match client with
    | Runtime_client_models.Claude_code -> "anthropic"
    | Codex -> "openai"
  in
  let model_json (model : Runtime_client_models.model) =
    let release = Model_release_evidence.default_model_json ~publisher ~model_id:model.api_name in
    `Assoc (Runtime_client_models.model_fields model @ [ "label", `String model.id; "release", release ])
  in
  Runtime_client_models.models_for_snapshot client declarations
  |> Result.map (fun models -> `List (List.map model_json models))
;;

let runtime_model_list_cmd =
  let client =
    Arg.(value & pos 0 (some Masc_cli_client_path.client_arg) None & info [] ~docv:"CLIENT")
  in
  let provider =
    Arg.(value & opt (some string) None & info [ "provider" ] ~docv:"PROVIDER"
      ~doc:"List the catalog's curated rows for one named provider instead of a client's.")
  in
  let usage = "runtime-model-list: pass either a CLIENT or --provider PROVIDER" in
  let run client provider =
    let open Result.Syntax in
    let read () =
      let* declarations, replacement = Runtime_model_catalog_boot.select_standalone () in
      let catalog_source = match replacement with
        | None -> "installed MASC model catalog"
        | Some _ -> "configured MASC model catalog"
      in
      let from_catalog rows = Result.map (fun rows -> catalog_source, rows) rows in
      match client, provider with
      | Some _, Some _ | None, None -> Error usage
      | Some Runtime_official_cli_install.Claude, None -> from_catalog (native_model_rows declarations Claude_code)
      | Some Codex, None -> from_catalog (native_model_rows declarations Codex)
      | Some (Antigravity | Kimi_code | Mistral_vibe | Muse_code | Grok_build as client), None ->
        let* rows = Runtime_wizard_inventory.installed_acp_model_rows ~client in
        Ok ("installed MASC runtime bindings", rows)
      | None, Some provider_id ->
        from_catalog (Runtime_wizard_inventory.provider_model_rows ~declarations provider_id)
    in
    match read () with
    | Error message -> prerr_endline message; 1
    | Ok (source, models) ->
      print_endline (Yojson.Safe.to_string (`Assoc [
        "source", `String source;
        "account_availability_verified", `Bool false;
        "models", models ]));
      0
  in
  Cmd.v (Cmd.info "runtime-model-list" ~doc:"List catalog model IDs and context limits for an official client or, with --provider, a named catalog provider; account availability is not verified.")
    Term.(const run $ client $ provider)

let runtime_model_info_cmd =
  let model = Arg.(required & pos 0 (some string) None & info [] ~docv:"MODEL") in
  let client = Arg.(value & opt (some wizard_model_client_arg) None & info [ "client" ] ~docv:"CLIENT") in
  let provider = Arg.(value & opt (some string) None & info ["provider"]
    ~doc:"Limit exact catalog metadata to this provider identity; no endpoint or model-name inference.") in
  let run model client provider =
    match Runtime_model_catalog_boot.select_standalone () with
    | Error message -> prerr_endline message; 1
    | Ok (declarations, _) ->
      match Runtime_client_models.context_in_snapshot ?client ?provider declarations model with
      | Some context ->
        print_endline (Yojson.Safe.to_string (`Assoc ["model", `String model; "max_context", `Int context])); 0
      | None -> 1
  in
  Cmd.v (Cmd.info "runtime-model-info" ~doc:"Read an exact model's declared context size from the selected catalog.")
    Term.(const run $ model $ client $ provider)
