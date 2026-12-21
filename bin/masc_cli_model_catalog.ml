open Cmdliner

let wizard_model_client_arg =
  Arg.enum [ "claude-code", Runtime_client_models.Claude_code; "codex", Runtime_client_models.Codex ]

let native_model_rows client =
  Llm_provider.Model_catalog.load_default ()
  |> Result.map (fun catalog ->
       `List
         (List.map (fun (model : Runtime_client_models.model) ->
              `Assoc [ "id", `String model.id
                     ; "api_name", `String model.api_name
                     ; "reasoning_effort",
                       (match model.reasoning_effort with
                        | Some effort -> `String (Llm_provider.Reasoning_effort.to_string effort)
                        | None -> `Null)
                     ; "label", `String model.id
                     ; "max_context", `Int model.max_context
                     ; "supports_image_input",
                       (match model.supports_image_input with
                        | Some value -> `Bool value
                        | None -> `Null)
                     ; "release", Model_release_evidence.default_model_json
                         ~publisher:(match client with
                           | Runtime_client_models.Claude_code -> "anthropic"
                           | Codex -> "openai")
                         ~model_id:model.api_name ])
            (Runtime_client_models.models client catalog)))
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
    let models_result = match client, provider with
      | Some _, Some _ | None, None -> Error usage
      | Some Runtime_official_cli_install.Claude, None -> native_model_rows Claude_code
      | Some Codex, None -> native_model_rows Codex
      | Some client, None ->
        (match Runtime_wizard_inventory.installed_acp_model_rows ~client with
         | Ok (`List []) -> Error "No ACP setup models are declared for this client."
         | rows -> rows)
      | None, Some provider_id -> Runtime_wizard_inventory.provider_model_rows provider_id
    in
    match models_result with
    | Error message -> prerr_endline message; 1
    | Ok models ->
      print_endline (Yojson.Safe.to_string (`Assoc [
        "source", `String "installed MASC model catalog";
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
    match Llm_provider.Model_catalog.load_default () with
    | Error message -> prerr_endline message; 1
    | Ok catalog ->
      let entries = match client with
        | None -> Llm_provider.Model_catalog.model_entries catalog
        | Some client -> Runtime_client_models.entries client catalog
      in
      let entries = match provider with
        | None -> entries
        | Some provider -> (match Agent_core.Provider_runtime_binding.find provider with
          | None -> []
          | Some binding ->
            let scoped = List.filter (fun (entry : Llm_provider.Model_catalog.model_entry) ->
              match entry.provider_name with
              | Some name -> name = binding.id || List.mem name binding.aliases
              | None -> false) entries in
            let has_exact_scoped = List.exists
              (fun (entry : Llm_provider.Model_catalog.model_entry) ->
                (match Llm_provider.Model_identifiers.Model_id.of_string model with
                 | Ok id -> Llm_provider.Model_identifiers.Model_id.equal entry.model_id id
                 | Error _ -> false)
                || Option.fold ~none:false ~some:(List.mem model) entry.supported_models)
              scoped in
            if has_exact_scoped then scoped else
            List.filter (fun (entry : Llm_provider.Model_catalog.model_entry) ->
              match entry.provider_name with
              | None -> true
              | Some name -> name = binding.id || List.mem name binding.aliases) entries) in
      (* A generic family prefix is not evidence for an unknown model. The
         explicit provider owns its scoped exact row; Codex owns its bare
         exact row. Conflicts within that chosen source remain unknown. *)
      let prefer_bare = match client, provider with
        | Some Runtime_client_models.Codex, None -> true
        | Some Runtime_client_models.Claude_code, _ | None, _
        | Some Runtime_client_models.Codex, Some _ -> false in
      match Runtime_client_models.context ~prefer_bare model entries with
      | Some context ->
        print_endline (Yojson.Safe.to_string (`Assoc ["model", `String model; "max_context", `Int context])); 0
      | None -> 1
  in
  Cmd.v (Cmd.info "runtime-model-info" ~doc:"Read an exact model's declared context size from the installed catalog.")
    Term.(const run $ model $ client $ provider)
