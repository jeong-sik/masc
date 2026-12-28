module Binding = Lane_webhook_binding
module Http = Masc_http_client
module R = Patchbay_fusion_receipt
module S = Patchbay_signal
module FC = Patchbay_first_class

open Result.Syntax

type terminal = {
  event : S.trigger_envelope;
  port : R.emit_port;
}

let terminal_of_event (event : S.trigger_envelope) =
  match event.fact with
  | S.Fusion_settled -> Some { event; port = R.Emit_settled }
  | S.Fusion_degraded -> Some { event; port = R.Emit_degraded }
  | S.Tool_called _ | S.Tool_succeeded _ | S.Tool_failed _ | S.Turn_closed
  | S.Approval _ | S.Task_submitted | S.Task_created | S.Task_transitioned _
  | S.Goal_phase_changed _ | S.Goal_criterion_reviewed
  | S.Verification_verdict _ | S.Addon_output_committed _
  | S.Addon_action_completed _ | S.Schedule_tick _ | S.Group_all_idle
  | S.Board_post_published | S.Board_comment_published | S.Board_upvoted
  | S.Walk_ended _ | S.Check_ended _ | S.Connector_message _ | S.Connector_answer _
  | S.Owner_mentioned _ | S.Tool_input _ ->
      None

type error = Binding of Binding.error | Fusion_evidence of string

let error_to_string = function
  | Binding error -> Binding.error_to_string error
  | Fusion_evidence detail -> "Fusion result unavailable: " ^ detail

(* The decision leaves the workspace only for an event the Fusion host itself
   published: the event names one run, its id is that run's, and the run's
   receipt holds the same preset, subject, ending and evidence. *)
let verified_result ~config (req : Patchbay_addon_driver.request) terminal =
  let source = terminal.event in
  let* preset = match source.source with
    | FC.Mod_fusion preset -> Ok (FC.slug_to_string preset)
    | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks
    | FC.Mod_verifier | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_tool _
    | FC.Mod_addon _ | FC.Mod_utility _ | FC.Mod_walk _ ->
        Error "the source is not a Fusion module" in
  let* pointer = match source.refs with
    | [r] when FC.equal_payload_ref_kind r.kind FC.Fusion_run_ref -> Ok r
    | [] | [_] | _ :: _ :: _ -> Error "the terminal must name exactly its Fusion run" in
  let masc_dir = Workspace.masc_dir config in
  let* event_id = R.finished_event_id ~request_id:pointer.id in
  if source.event_id <> event_id || req.source_event_id <> source.event_id
     || req.subject_key <> source.subject_key || req.refs <> source.refs
     || req.input_revision_digest <> S.envelope_revision_digest source
  then Error "the admitted action and terminal occurrence do not agree"
  else
    let* receipt = R.read_receipt ~masc_dir ~request_id:pointer.id in
    match receipt with
    | None -> Error "the producing Fusion receipt is missing"
    | Some row ->
        if row.preset_slug <> preset || row.subject_key <> source.subject_key
        then Error "the producing Fusion receipt names a different source"
        else match row.phase with
          | R.Dispatched -> Error "the producing Fusion run has no terminal result"
          | R.Terminal_pending_emit {port;evidence_revision_digest;ended_at = _}
          | R.Emitted {port;evidence_revision_digest} ->
              if not (R.equal_emit_port port terminal.port) || evidence_revision_digest <> pointer.revision_digest
              then Error "the producing Fusion receipt names a different result"
              else
                (try Fusion_evidence_store.read_delivery_result ~masc_dir ~run_id:pointer.id
                       ~expected_digest:evidence_revision_digest
                 with Sys_error _ | Unix.Unix_error _ -> Error "cannot read the terminal evidence")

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
  | Failed_before_post of External_activity.detail_code * string
  | Post_outcome_unknown of External_activity.detail_code * string

let http_status code =
  if code >= 200 && code < 300 then Acknowledged code else Unconfirmed_response code

let response_outcome = function
  | Ok (reply : Http.response) -> http_status reply.status
  | Error Http.Pool_unavailable ->
      Failed_before_post (External_activity.Transport_unavailable, "HTTP client unavailable")
  | Error (Http.Request_failed reason) ->
      match reason with
      | Http.Pool.Connect_failed _ ->
          Failed_before_post (External_activity.Connect_failed, "connection could not be established")
      | Connect_held_back _ ->
          Failed_before_post (External_activity.Connect_failed, "connection was not opened")
      | Invalid_request _ ->
          Failed_before_post (External_activity.Payload_invalid, "HTTP client refused the request")
      | Body_limit_exceeded {status; _} ->
          (* The peer already returned this status. Its response body is never
             evidence for an action or an input to a later cable. *)
          http_status status
      | Timed_out _ | Idle_timed_out _ ->
          Post_outcome_unknown (External_activity.Timeout, "HTTP exchange timed out")
      | Exchange_failed _ ->
          Post_outcome_unknown (External_activity.Transport_unavailable, "HTTP exchange lost its response")

let result ~delivery_id (connection : Binding.connection) outcome =
  let status, code, detail = match outcome with
    | Acknowledged code ->
        Lane_addon_action.Package_confirmed, Some code, "receiver accepted the HTTP request"
    | Unconfirmed_response code ->
        Package_outcome_unknown, Some code, "receiver returned a non-success HTTP status"
    | Failed_before_post (_, reason) -> Package_failed_before_effect, None, reason
    | Post_outcome_unknown (_, reason) -> Package_outcome_unknown, None, reason in
  let result = `Assoc ([
    "delivery_id", `String delivery_id;
    "binding_id", `String connection.binding_id;
    "connection_identity", Binding.identity_to_json connection.identity;
    "detail", `String detail ]
    @ match code with None -> [] | Some code -> ["http_status", `Int code]) in
  { Lane_addon_action.status; result; output = None }, detail

let payload_fields (req : Patchbay_addon_driver.request) (connection : Binding.connection) =
  [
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

let binding_detail_code = function
  | Binding.Credential_unavailable -> External_activity.Missing_credential
  (* Nobody's authority could be read, so nobody's changed. *)
  | Binding.Identity_unread -> External_activity.Transport_unavailable
  | Binding.Configuration_unavailable | Binding_unavailable | Direction_mismatch
  | Operator_authority_required | Owner_mismatch | Identity_unavailable
  | Invalid_signature | Authority_changed | Protocol_mismatch ->
      External_activity.Authority_changed

let send ~config ~transport ~url ~(admitted : Binding.connection) ~delivery_id
    ~payload ~max_reply_bytes =
  let refusal code reason = Failed_before_post (code, reason) in
  match transport.resolve (Uri.of_string url) with
  | Error (Outbound_address.Resolver_failed _) ->
      refusal External_activity.Dns_failed "destination DNS resolution failed"
  | Error ((Missing_host | Local_host_name | No_address | Refused_address _ | Non_ip_address) as rejection) ->
      refusal External_activity.Dns_failed (Outbound_address.host_refusal_to_string rejection)
  | Ok [] -> refusal External_activity.Dns_failed "destination has no admitted addresses"
  | Ok resolved_addresses ->
      (* DNS and queue admission both yield. Use the current credential only
         after verifying that this exact destination and principal still own
         the same grant, immediately before signing and dispatch. *)
      let current = Binding.resolve_outbound ~config ~installation_id:admitted.installation_id
          ~binding_id:admitted.binding_id in
      match current with
      | Error reason -> refusal (binding_detail_code reason) (Binding.error_to_string reason)
      | Ok current ->
          match Binding.same_authority admitted (Binding.outbound_connection current) with
          | Error reason -> refusal (binding_detail_code reason) (Binding.error_to_string reason)
          | Ok () ->
              match Lane_webhook_wire.encode ~outbound:current ~now:(Time_compat.now ())
                      ~delivery_id ~payload with
              | Error reason -> refusal External_activity.Payload_invalid reason
              | Ok message ->
                  transport.post ~resolved_addresses ~url ~headers:message.headers
                    ~body:message.body ~max_reply_bytes |> response_outcome

let prepare_bound ~config ?terminal (req : Patchbay_addon_driver.request) selected =
  let admitted = Binding.outbound_connection selected in
  let url = Binding.destination selected in
  let delivery_id = req.request_id in
  let fields = payload_fields req admitted in
  let public = `Assoc fields in
  let* transmitted = match terminal with
    | None -> Ok public
    | Some terminal ->
        Result.map_error (fun detail -> Fusion_evidence detail)
          (Result.map (fun result -> `Assoc (("fusion_result", result) :: fields))
             (verified_result ~config req terminal)) in
  (* Status readers keep the pointer and its immutable digest. Only the selected
     external recipient gets the decision. *)
  let retained_input = `Assoc [
    "delivery_id", `String delivery_id; "authority_revision", `String admitted.authority_revision;
    "payload", public ] in
  let transport = Option.value ~default:transport (Eio.Fiber.get transport_key) in
  let perform ~max_reply_bytes =
    let outcome = send ~config ~transport ~url ~admitted ~delivery_id ~payload:transmitted ~max_reply_bytes in
    let detail, delivery =
      match outcome with
      | Acknowledged status -> None, External_activity.Acknowledged status
      | Unconfirmed_response status -> Some External_activity.Http_error, External_activity.Unknown (Some status)
      | Failed_before_post (code, _) -> Some code, External_activity.Not_dispatched
      | Post_outcome_unknown (code, _) -> Some code, External_activity.Unknown None
    in
    External_activity_capture.webhook ~base_path:config.Workspace.base_path ~connection:admitted
      ~key:delivery_id ~at:(Time_compat.now ()) ?detail delivery;
    result ~delivery_id admitted outcome in
  Ok { Lane_addon_instance.identity = admitted.identity;
       configuration_revision = admitted.configuration_revision; retained_input; perform }

let selected_binding ~config (req : Patchbay_addon_driver.request) =
  Binding.find_outbound ~config ~run_id:req.run_id
    ~installation_id:req.installation_id ~action_id:req.action_id

let executor ~config ?terminal req =
  let* selected = Result.map_error (fun e -> Binding e) (selected_binding ~config req) in
  match selected with
  | Lane_addon_action_dispatch.Package_at_revision revision ->
      Ok (Lane_addon_action_dispatch.Package_at_revision revision)
  | Lane_addon_action_dispatch.Host_webhook selected ->
      Result.map (fun host -> Lane_addon_action_dispatch.Host_webhook host)
        (prepare_bound ~config ?terminal req selected)

let preflight ~config ~terminal req =
  match selected_binding ~config req with
  | Ok (Lane_addon_action_dispatch.Host_webhook selected) ->
      Result.map Option.some (prepare_bound ~config ~terminal req selected)
  (* A package Act has no dependency on the webhook configuration. A
     declaration that cannot be read now is read again when the action is
     sent, and refused there. *)
  | Ok (Lane_addon_action_dispatch.Package_at_revision _) | Error _ -> Ok None

module For_testing = struct
  type nonrec transport = transport = {
    resolve : Uri.t -> (Eio.Net.Ipaddr.v4v6 list, Outbound_address.host_refusal) result;
    post : resolved_addresses:Eio.Net.Ipaddr.v4v6 list -> url:string ->
      headers:(string * string) list -> body:string -> max_reply_bytes:int ->
      (Http.response, Http.failure) result;
  }
  let with_transport transport f = Eio.Fiber.with_binding transport_key transport f
end
