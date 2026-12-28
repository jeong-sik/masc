let id = Build_identity.runtime_instance_id

type refusal =
  | Required
  | Ambiguous
  | Changed

let headers_for cache =
  Httpun.Headers.of_list
    (Http_server_eio.Response.scoped_headers ()
     @ Server_sse_headers.stream cache
     @ [ Sse_wire.instance_header, id
       ; Server_mcp_transport_http_headers.observer_idle_timeout_header,
         string_of_int Server_mcp_transport_http_headers.observer_idle_timeout_ms ])
;;

let response_headers () = headers_for Server_sse_headers.Revalidate
let private_response_headers () = headers_for Server_sse_headers.Private_no_store

let replay_headers handshake replay =
  let missed_through =
    match replay with
    | Some { Sse.continuity = Sse.After_gap { missed_through }; _ } -> Some missed_through
    | Some { Sse.continuity = Sse.Continuous; _ } | None -> None
  in
  Sse_wire.observer_response_headers (Sse_wire.observer_after_replay handshake ~missed_through)
  @ [ Server_mcp_transport_http_headers.observer_idle_timeout_header,
      string_of_int Server_mcp_transport_http_headers.observer_idle_timeout_ms ]
;;

let named (request : Httpun.Request.t) =
  Httpun.Headers.get_multi request.headers Sse_wire.instance_header
;;

let admit request =
  match named request with
  | [] -> Error Required
  | [ expected ] -> if String.equal expected id then Ok () else Error Changed
  | _ :: _ :: _ -> Error Ambiguous
;;

let admit_if_named request =
  match named request with
  | [] -> Ok ()
  | _ :: _ -> admit request
;;

let refuse refusal reqd =
  let status, code, detail =
    match refusal with
    | Required ->
      `Bad_request, Server_refusal.Code.(Observer Observer_instance_required),
      "A native query requires its original observer instance"
    | Ambiguous ->
      `Bad_request, Server_refusal.Code.(Observer Observer_instance_ambiguous),
      "The observer instance must occur exactly once"
    | Changed ->
      `Conflict, Server_refusal.Code.(Observer Observer_instance_changed),
      "The server was restarted since the original observation"
  in
  Http_server_eio.Response.json_value ~status (Server_refusal.json ~code detail) reqd
;;
