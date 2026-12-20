module H = Http_server_eio
module Scope = Server_observer_scope
module Response = Server_sse_response
module Reader = Server_keeper_event_readers
module Identity = Keeper_identity_tools
module Wire = Server_connector_change_wire
module Headers = Server_mcp_transport_http_headers

let reply request reqd status json =
  H.Response.json_value ~request ~status ~extra_headers:["cache-control", "private, no-store"] json reqd

let invalid request reqd =
  reply request reqd `Bad_request (Server_refusal.json "invalid connector change selection")

let with_operator ~owner ~admission ~keeper ~provider_id request reqd handle =
  let config = Scope.stream_config owner in
  let authorized () =
    Scope.stream_is_current owner && Reader.manages_operator admission ~keeper in
  let forbidden () = reply request reqd `Forbidden (Server_refusal.json "operator access required") in
  let missing () = reply request reqd `Not_found (Server_refusal.json "connection not available") in
  if not (Keeper_config.validate_name keeper) then invalid request reqd
  else if not (authorized ()) then forbidden ()
  else match Keeper_meta_store.read_meta config keeper with
    | Ok None | Error _ -> missing ()
    | Ok (Some _) ->
      match Server_keeper_oauth.provider_of_id provider_id with
      | Error _ -> missing ()
      | Ok provider when not (String.equal provider.id provider_id) -> missing ()
      | Ok provider ->
        if authorized () then handle ~config ~provider ~authorized else forbidden ()

(* This picker is separate from the general account roster. Only a
   deliberate operator selection reads the host login. No discovery or
   renewal takes place here. *)
let accounts state _actor (request : Httpun.Request.t) reqd =
  match Reader.current (), Scope.capture_or_admit_stream ~state request with
  | None, _ -> Server_auth_gate_wrappers.respond_request_authority_missing reqd
  | Some _, Error error -> Scope.refuse_stream error reqd
  | Some admission, Ok owner ->
    match Uri.query (Uri.of_string request.target) with
    | [ "keeper", [keeper]; "provider", [provider_id] ]
    | [ "provider", [provider_id]; "keeper", [keeper] ] ->
      with_operator ~owner ~admission ~keeper ~provider_id request reqd
        (fun ~config ~provider ~authorized ->
          let row account =
            let fields =
              match Identity.catalog_watch_selection ~config ~keeper_name:keeper
                      ~provider ~account ~authorized ~now:Time_compat.now with
              | Error reason -> ["unavailable", `String (Wire.setup_failure reason)]
              | Ok (catalog, revision) ->
                [ "revision", `String revision; "discovered_at", `Float catalog.discovered_at
                ; "tools", `Int (List.length catalog.tools) ]
            in
            `Assoc (("account", `String (Keeper_oauth_account.to_string account)) :: fields)
          in
          match Identity.attached_accounts ~base_path:config.base_path ~keeper_name:keeper ~provider_id with
          | Error _ -> reply request reqd `Service_unavailable (Server_refusal.json "accounts unavailable")
          | Ok accounts ->
            let rows = List.map row accounts in
            if not (authorized ()) then reply request reqd `Conflict (Server_refusal.json "selection changed")
            else reply request reqd `OK (`Assoc [
              "instance", `String (Scope.stream_instance owner);
              "keeper", `String keeper; "provider", `String provider_id;
              "limits", Wire.limits; "accounts", `List rows ]))
    | _ -> invalid request reqd

let serve ~sw ~clock ~owner ~provider ~authorized (selected : Wire.request) reqd =
  let config = Scope.stream_config owner in
  let headers = Scope.private_response_headers ~instance:(Scope.stream_instance owner) in
  let response = Response.respond ~sw ~clock ~flush_headers_immediately:true
      ~stalled_after_s:Headers.sse_stalled_after_s reqd (Httpun.Response.create ~headers `OK) in
  let heartbeat () = not (Response.is_closed response) in
  let send event_type json =
    authorized () && heartbeat () &&
    match Response.send response (Sse_wire.format_event_yojson ~event_type json) with
    | Written -> true
    | Closed | Stalled -> false
  in
  let observe () =
    let deadline_s = Keeper_runtime_resolved.provider_call_deadline_sec () in
    let prepare () =
      Identity.prepare_catalog_watch ~post:(Mcp_client.http_post ~clock ~deadline_s)
        ~config ~keeper_name:selected.keeper ~provider ~account:selected.account
        ~discovered_at:selected.discovered_at ~revision:selected.revision
        ~authorized ~now:Time_compat.now in
    let project = Wire.project selected ~now:Time_compat.now in
    let on_event event = match project event with
      | Some (kind, json) -> send kind json
      | None -> false in
    (* An idle MCP server can legitimately have nothing to say. The browser's
       stream owns the lifetime, including the silent intervals. *)
    let ending = Keeper_catalog_watch.run ~clock ~heartbeat_s:Headers.sse_ping_interval_s
        ~opening_timeout_s:deadline_s ~authorized ~heartbeat ~prepare
        ~transport:(Mcp_client_listen.http ~clock ~idle_timeout_sec:Float.infinity)
        ~max_frame_bytes:(H.Request.max_body_bytes ()) ~resources:selected.resources ~on_event in
    ignore (send "end" (`Assoc ["reason", `String (Wire.ending ending)]))
  in
  Response.serve ~sw response (fun () ->
    Eio.Fiber.first (fun () -> Scope.await_stream_replaced owner) observe)

let identifiers_allowed ~(config : Workspace.config) (selected : Wire.request) =
  match selected.resources with
  | [] -> true
  | resources ->
    let policy = Keeper_secret_redaction.snapshot ~base_path:config.base_path ~keeper_name:selected.keeper in
    List.for_all (fun uri -> String.equal uri (Keeper_secret_redaction.redact_text policy uri)) resources

let start ~sw ~clock state _actor request reqd =
  match Reader.current (), Scope.admit_stream ~state request with
  | None, _ -> Server_auth_gate_wrappers.respond_request_authority_missing reqd
  | Some _, Error error -> Scope.refuse_stream error reqd
  | Some admission, Ok owner ->
    let config = Scope.stream_config owner in
    let start fields =
      match Wire.parse fields with
      | Error _ -> invalid request reqd
      | Ok selected ->
        with_operator ~owner ~admission ~keeper:selected.keeper ~provider_id:selected.provider request reqd
          (fun ~config ~provider ~authorized ->
            if not (identifiers_allowed ~config selected) then invalid request reqd
            else if not (authorized ()) then
              reply request reqd `Conflict (Server_refusal.json "selection changed")
            else serve ~sw ~clock ~owner ~provider ~authorized selected reqd)
    in
    H.Request.read_body_async reqd (fun body ->
      match Server_json_object_body.fields body with
      | Error _ -> invalid request reqd
      | Ok fields ->
        match Workspace.validate_expected_workspace ~config (`Assoc fields) with
        | Error error ->
          let status, json = Server_refusal.expected_workspace_error error in
          reply request reqd status json
        | Ok (`Assoc fields) -> start fields
        | Ok _ -> invalid request reqd)

let add_routes ~sw ~clock router =
  let path = "/api/v1/connector-changes" in
  let admin = Server_route.Private_token_permission Masc_domain.CanAdmin in
  router
  |> Server_route.get admin path accounts
  |> Server_route.post admin path (start ~sw ~clock)
