(* server_routes_http_routes_setup — HTTP routes of the Setup surface.

   The /api/v1/setup/* routes of the workspace: signing an account in,
   the login folders no account uses, and the key of a declared provider.
   Server_routes_http_routes_dashboard.add_routes registers this group in the
   middle of its own pipeline. *)

module Http = Http_server_eio

let add_routes router =
  router
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/setup/host-accounts/login" (fun state actor req reqd ->
           Http.Request.read_body_async reqd (fun body ->
             Server_setup_account_login.start
               ~owner:(Server_setup_account_login.Operator { actor })
               ~base_path:(Mcp_server.workspace_config state).base_path ~body req reqd))
  |> Server_route.prefix_get (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/setup/host-accounts/login/" (fun state actor req reqd ->
           Server_setup_account_login.status
             ~owner:(Server_setup_account_login.Operator { actor })
             ~base_path:(Mcp_server.workspace_config state).base_path req reqd)
  |> Server_route.prefix_post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/setup/host-accounts/login/" (fun state actor req reqd ->
           Http.Request.read_body_async reqd (fun body ->
             Server_setup_account_login.control
               ~owner:(Server_setup_account_login.Operator { actor })
               ~base_path:(Mcp_server.workspace_config state).base_path ~body req reqd))
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/setup/host-accounts/unused" (fun state _actor req reqd ->
           Server_setup_unused_accounts.list
             ~base_path:(Mcp_server.workspace_config state).base_path req reqd)
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/setup/credential" (fun _state _agent_name req reqd ->
           Http.Request.read_body_async reqd (fun body ->
             let reject message = Http.Response.json_value ~status:`Bad_request ~request:req
               (`Assoc ["ok", `Bool false; "error", `String message]) reqd in
             let decoded = try Some (Yojson.Safe.from_string body) with Yojson.Json_error _ -> None in
             match decoded with
             | Some (`Assoc ([ _; _; _ ] as fields)) ->
               (match List.assoc_opt "provider_id" fields, List.assoc_opt "secret" fields,
                      List.assoc_opt "source_revision" fields, Runtime_config_file.config_path () with
                | Some (`String provider_id), Some (`String secret),
                  Some (`String source_revision), Some runtime_config_path ->
                  (match Runtime_config_projection.config_source_revision_of_hex source_revision with
                   | Error error ->
                     reject ("source_revision: " ^ Agent_core_sha256.hex_error_to_string error)
                   | Ok expected_source_revision ->
                  match Runtime_setup_credentials.save ~secret () with
                   | Error error -> reject (Runtime_setup_credentials.error_message error)
                   | Ok pending -> Eio.Switch.run (fun sw ->
                     Eio.Switch.on_release sw (fun () -> Runtime_setup_credentials.remove_uncommitted pending);
                     match Runtime_setup_credentials.apply_to_provider ~runtime_config_path ~provider_id
                       ~expected_source_revision pending with
                     | Error error -> reject (Runtime_setup_credentials.error_message error)
                     | Ok receipt ->
                         let commit = Runtime_config_projection.Config_commit_wire.of_receipt receipt in
                         Http.Response.json_value ~request:req
                           (Runtime_commit_wire.Credential.to_yojson ~provider_id
                              ~expected_source_revision commit) reqd))
                | _ -> reject "Select a configured provider and enter its API key.")
             | _ -> reject "Expected a provider selection and API key."))
