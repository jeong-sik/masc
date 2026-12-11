let route path =
  match String.split_on_char '/' path with
  | ["";"api";"v1";"keepers";keeper;"webhook-credentials"] when keeper<>"" -> Some (Uri.pct_decode keeper)
  | _ -> None
let text fields name = match List.assoc_opt name fields with
  | Some (`String value) when value<>"" -> Ok value
  | Some _ | None -> Error (name ^ " requires a nonempty string")
let parse body =
  let open Result.Syntax in
  try match Yojson.Safe.from_string body with
    | `Assoc fields when List.sort String.compare (List.map fst fields)
        = ["binding_id";"expected_source_revision";"installation_id";"key"] ->
        let* installation_id = text fields "installation_id" in
        let* binding_id = text fields "binding_id" in
        let* expected_source_revision = text fields "expected_source_revision" in
        let+ key = text fields "key" in installation_id,binding_id,expected_source_revision,key
    | _ -> Error "expected installation_id, binding_id, expected_source_revision and key"
  with Yojson.Json_error _ -> Error "invalid credential request JSON"
let handle_post state ~caller ~keeper request reqd body =
  let respond status json = Server_auth.respond_json_value_with_cors ~status request reqd json in
  match parse body with
  | Error reason -> respond `Bad_request (`Assoc ["error",`String reason])
  | Ok (installation_id,binding_id,expected_source_revision,key) ->
      let config = Mcp_server.workspace_config state in
      match Lane_webhook_binding.provision ~config ~caller ~keeper ~installation_id ~binding_id ~expected_source_revision ~key with
      | Ok () -> respond `OK (`Assoc ["state",`String "provisioned";"installation_id",`String installation_id;"binding_id",`String binding_id])
      | Error error ->
          let status = match error with
            | Lane_webhook_grant.Permission_denied | Connection_denied -> `Forbidden
            | Declaration_changed -> `Conflict | Storage_unavailable -> `Service_unavailable in
          respond status (`Assoc ["error",`String (Lane_webhook_grant.error_to_string error)])
