module Binding = Lane_webhook_binding
module Http = Masc_http_client

type transport = {
  resolve : Uri.t -> (Eio.Net.Ipaddr.v4v6 list, Outbound_address.host_refusal) result;
  post : resolved_addresses:Eio.Net.Ipaddr.v4v6 list -> url:string ->
    headers:(string * string) list -> body:string -> max_reply_bytes:int ->
    (Http.response, Http.failure) result;
}

let transport = {
  resolve = (fun uri ->
    match Eio_context.get_net_opt () with
    | None -> Error (Outbound_address.Resolver_failed "server network context unavailable")
    | Some net -> Outbound_address.resolve_allowed_host ~net uri);
  post = (fun ~resolved_addresses ~url ~headers ~body ~max_reply_bytes ->
    match Eio_context.get_clock_opt () with
    | None -> Error Http.Pool_unavailable
    | Some clock ->
        Http.request ~clock ~timeout_sec:Http.default_request_timeout_sec
          ~max_body_bytes:max_reply_bytes ~resolved_addresses ~method_:`POST ~url ~headers ~body ());
}

let transport_key : transport Eio.Fiber.key = Eio.Fiber.create_key ()

type outcome =
  | Acknowledged of int
  | Unconfirmed_response of int
  | Failed_before_post of string
  | Post_outcome_unknown of string

let http_status code =
  if code >= 200 && code < 300 then Acknowledged code else Unconfirmed_response code

let response_outcome = function
  | Ok (reply : Http.response) -> http_status reply.status
  | Error Http.Pool_unavailable -> Failed_before_post "HTTP client unavailable"
  | Error (Http.Request_failed reason) ->
      match reason with
      | Http.Pool.Connect_failed _ -> Failed_before_post "connection could not be established"
      | Connect_held_back _ -> Failed_before_post "connection was not opened"
      | Invalid_request _ -> Failed_before_post "HTTP client refused the request"
      | Body_limit_exceeded {status; _} ->
          (* The peer already returned this status. Its response body is never
             evidence for an action or an input to a later cable. *)
          http_status status
      | Timed_out _ | Idle_timed_out _ -> Post_outcome_unknown "HTTP exchange timed out"
      | Exchange_failed _ -> Post_outcome_unknown "HTTP exchange lost its response"

let result ~delivery_id (connection : Binding.connection) outcome =
  let status, code, detail = match outcome with
    | Acknowledged code ->
        Lane_addon_action.Package_confirmed, Some code, "receiver accepted the HTTP request"
    | Unconfirmed_response code ->
        Package_outcome_unknown, Some code, "receiver returned a non-success HTTP status"
    | Failed_before_post reason -> Package_failed_before_effect, None, reason
    | Post_outcome_unknown reason -> Package_outcome_unknown, None, reason in
  let result = `Assoc ([
    "delivery_id", `String delivery_id;
    "binding_id", `String connection.binding_id;
    "connection_identity", Binding.identity_to_json connection.identity;
    "detail", `String detail ]
    @ match code with None -> [] | Some code -> ["http_status", `Int code]) in
  { Lane_addon_action.status; result; output = {rows = []; coverage = []} }, detail

let payload (req : Patchbay_addon_driver.request) (connection : Binding.connection) =
  `Assoc [
    "source_event_id", `String req.source_event_id;
    "subject_key", `String req.subject_key;
    "input_revision_digest", `String req.input_revision_digest;
    "refs", `List (List.map Patchbay_addon_chain.payload_ref_to_yojson req.refs);
    "patch_id", `String req.patch_id;
    "cable_id", `String req.cable_id;
    "action_id", `String req.action_id;
    "connection", `Assoc [
      "run_id", `String connection.run_id;
      "installation_id", `String connection.installation_id;
      "binding_id", `String connection.binding_id;
      "principal_fingerprint", `String connection.principal_fingerprint;
      "identity", Binding.identity_to_json connection.identity ] ]

let send ~config ~transport ~url ~(admitted : Binding.connection) ~delivery_id
    ~payload ~max_reply_bytes =
  let refusal reason = Failed_before_post reason in
  match transport.resolve (Uri.of_string url) with
  | Error (Outbound_address.Resolver_failed _) -> refusal "destination DNS resolution failed"
  | Error ((Missing_host | Local_host_name | No_address | Refused_address _ | Non_ip_address) as rejection) ->
      refusal (Outbound_address.host_refusal_to_string rejection)
  | Ok [] -> refusal "destination has no admitted addresses"
  | Ok resolved_addresses ->
      (* DNS and queue admission both yield. Use the current credential only
         after verifying that this exact destination and principal still own
         the same grant, immediately before signing and dispatch. *)
      let current = Binding.resolve_outbound ~config ~installation_id:admitted.installation_id
          ~binding_id:admitted.binding_id in
      match current with
      | Error reason -> refusal (Binding.error_to_string reason)
      | Ok current ->
          match Binding.same_authority admitted (Binding.outbound_connection current) with
          | Error reason -> refusal (Binding.error_to_string reason)
          | Ok () ->
              match Lane_webhook_wire.encode ~outbound:current ~now:(Time_compat.now ())
                      ~delivery_id ~payload with
              | Error reason -> refusal reason
              | Ok message ->
                  transport.post ~resolved_addresses ~url ~headers:message.headers
                    ~body:message.body ~max_reply_bytes |> response_outcome

let prepare ~config (req : Patchbay_addon_driver.request) =
  let ( let* ) = Result.bind in
  let* selected = Binding.find_outbound ~config ~run_id:req.run_id
      ~installation_id:req.installation_id ~action_id:req.action_id in
  match selected with
  | None -> Error Binding.Authority_changed
  | Some selected ->
      let admitted = Binding.outbound_connection selected in
      let url = Binding.destination selected in
      let delivery_id = req.request_id in
      let payload = payload req admitted in
      let retained_input = `Assoc [
        "delivery_id", `String delivery_id; "authority_revision", `String admitted.authority_revision;
        "payload", payload ] in
      let transport = Option.value ~default:transport (Eio.Fiber.get transport_key) in
      let perform ~max_reply_bytes =
        send ~config ~transport ~url ~admitted ~delivery_id ~payload ~max_reply_bytes
        |> result ~delivery_id admitted in
      Ok { Lane_addon_runtime.identity = admitted.identity;
        configuration_revision = admitted.configuration_revision; retained_input; perform }

module For_testing = struct
  type nonrec transport = transport = {
    resolve : Uri.t -> (Eio.Net.Ipaddr.v4v6 list, Outbound_address.host_refusal) result;
    post : resolved_addresses:Eio.Net.Ipaddr.v4v6 list -> url:string ->
      headers:(string * string) list -> body:string -> max_reply_bytes:int ->
      (Http.response, Http.failure) result;
  }
  let with_transport transport f = Eio.Fiber.with_binding transport_key transport f
  let with_resolver resolve f = with_transport {transport with resolve} f
end
