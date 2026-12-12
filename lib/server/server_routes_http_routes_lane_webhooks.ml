module H = Http_server_eio
module Ingress = Lane_webhook_ingress
let prefix = "/api/v1/lane-webhooks/"
let evidence_path = "/api/v1/lane-webhook-receipts/"

let reply request reqd status value =
  H.Response.json_value ~request ~status ~extra_headers:["cache-control","no-store"] value reqd

let failure request reqd status detail = reply request reqd status (Server_refusal.json detail)
let tail ~prefix request =
  let uri = Uri.of_string request.Httpun.Request.target in
  let path = Uri.path uri in
  if Uri.query uri<>[] || not (String.starts_with ~prefix path) then [] else
    String.sub path (String.length prefix) (String.length path-String.length prefix)
    |> String.split_on_char '/'

let receive request reqd =
  match tail ~prefix request, Server_auth.current_server_state () with
  | _,None -> failure request reqd `Service_unavailable "workspace unavailable"
  | [installation_id;binding_id],Some state when installation_id<>"" && binding_id<>"" ->
      let config = Mcp_server.workspace_config state in
      H.Request.read_body_async_with_limit reqd ~max_bytes:H.Request.max_body_bytes
        ~on_error:(function
          | H.Request.Too_large _ -> failure request reqd `Payload_too_large "request too large"
          | Internal _ -> failure request reqd `Bad_request "request body unavailable")
        ~on_body:(fun body ->
          match Ingress.accept ~config ~installation_id ~binding_id ~headers:(Httpun.Headers.to_list request.headers) ~body with
          | Ok {event_id;acceptance} ->
              let status = match acceptance with Lane_webhook_ingress_store.Retained -> "retained" | Already_retained -> "already_retained" in
              reply request reqd `Accepted (`Assoc ["event_id",`String event_id;"state",`String status])
          | Error Ingress.Binding_not_found -> failure request reqd `Not_found "webhook binding unavailable"
          | Error Authentication_failed -> failure request reqd `Unauthorized "invalid webhook signature"
          | Error (Invalid_payload _) -> failure request reqd `Bad_request "invalid signed webhook payload"
          | Error Delivery_conflict -> failure request reqd `Conflict "delivery ID already identifies another receipt"
          | Error Service_unavailable -> failure request reqd `Service_unavailable "webhook unavailable")
  | _,Some _ -> failure request reqd `Not_found "unknown webhook route"

let read state _caller request reqd =
  let config = Mcp_server.workspace_config state in
  let operator = Server_auth.request_credential_standing () = Server_auth.Operator_credential in
  let can_read_keeper keeper = match Server_auth_context.current () with
    | Some {caller;state} -> Server_auth_context.check_keeper_access ~state ~caller ~scope:Private_read ~keeper
    | None -> false in
  let read_event event_id raw =
    let event_id = Uri.pct_decode event_id in
    match Lane_webhook_ingress_store.authorized_body ~config ~operator ~can_read_keeper ~event_id with
    | Ok (Some (_,body)) when raw -> H.Response.bytes ~content_type:"application/json"
        ~headers:["cache-control","no-store";"x-content-type-options","nosniff"] body reqd
    | Ok (Some (row,body)) ->
        (match Lane_webhook_ingress_store.evidence_json ~decode:Lane_webhook_wire.payload row body with
         | Ok value -> reply request reqd `OK value
         | Error _ -> failure request reqd `Service_unavailable "webhook evidence unavailable")
    | Ok None -> failure request reqd `Not_found "webhook receipt unavailable"
    | Error _ -> failure request reqd `Service_unavailable "webhook evidence unavailable" in
  match tail ~prefix:evidence_path request with
  | [event_id;"body"] when event_id<>"" -> read_event event_id true
  | [event_id] when event_id<>"" -> read_event event_id false
  | _ -> failure request reqd `Not_found "unknown receipt route"

let activity state _actor request reqd =
  let module A = External_activity in
  let module Access = Server_auth_context in
  let bad_cursor () = failure request reqd `Bad_request "invalid activity cursor" in
  match Access.current () with
  | Some { caller; state = authz } when Access.is_admin_session caller ->
      let read before =
        (* Match the timeline's roster: operator and owned personal Keepers.
           A grant for someone else's shared Keeper does not expand this feed. *)
        let readers = Access.visible_keeper_names ~state:authz caller
          |> List.filter (fun keeper -> Access.can_read_keeper_private ~state:authz caller ~keeper)
          |> List.filter_map (fun name ->
            Lane_webhook_grant.subject_in ~state:authz name
            |> Option.map (fun principal -> A.Keeper { name; principal })) in
        let base_path = (Mcp_server.workspace_config state).base_path in
        match A.page ~base_path ~readers:(A.Installation :: readers) ~before with
        | Ok json -> reply request reqd `OK json
        | Error Invalid_cursor -> bad_cursor ()
        | Error Unavailable -> failure request reqd `Service_unavailable "external activity unavailable" in
      (match Uri.query (Uri.of_string request.Httpun.Request.target) with
       | [] -> read None
       | ["before", [id]] when id <> "" -> read (Some id)
       | _ -> bad_cursor ())
  | Some _ | None -> failure request reqd `Forbidden "administrator session required"

let add_routes router =
  router
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v1/external-activity" activity
  |> Server_route.prefix_post (Server_route.Self_authenticated Route_access.Signed_addon_webhook) prefix receive
  |> Server_route.prefix_get (Server_route.Tool_actor {tool_name="masc_lane_evidence"}) evidence_path read
