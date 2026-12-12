open Result.Syntax
module B = Lane_webhook_binding
module S = Lane_webhook_ingress_store

type error =
  | Binding_not_found | Authentication_failed | Invalid_payload of string
  | Delivery_conflict | Service_unavailable
type receipt = { event_id : string; acceptance : S.acceptance }

let binding_error = function
  | B.Binding_unavailable | Direction_mismatch | Operator_authority_required | Owner_mismatch
  | Identity_unavailable | Authority_changed -> Binding_not_found
  | Invalid_signature | Protocol_mismatch -> Authentication_failed
  | Credential_unavailable | Configuration_unavailable -> Service_unavailable

let accept_resolved ~resolve ~after_commit ~config ~now ~headers ~body =
  let* selected = resolve () |> Result.map_error binding_error in
  let* authenticated = Lane_webhook_wire.authenticate ~inbound:selected ~now ~headers ~body
    |> Result.map_error (function Lane_webhook_wire.Invalid_authentication -> Authentication_failed
                           | Invalid_payload detail -> Invalid_payload detail) in
  let connection = B.inbound_connection selected in
  let* current = resolve () |> Result.map_error binding_error in
  let* () = B.same_authority connection (B.inbound_connection current) |> Result.map_error binding_error in
  let origin : S.origin = {run_id=connection.run_id;installation_id=connection.installation_id;
    binding_id=connection.binding_id;output_id=B.output_id selected;identity=connection.identity;
    protocol=connection.protocol;principal_fingerprint=connection.principal_fingerprint;authority_revision=connection.authority_revision;
    configuration_revision=connection.configuration_revision} in
  let* row,acceptance = S.admit ~config ~origin ~observed_at:now ~delivery_id:authenticated.delivery_id ~body
    |> Result.map_error (function
      | S.Conflicting_delivery -> Delivery_conflict
      | Storage_error detail ->
          Log.Keeper.warn "webhook receipt storage failed: %s" detail;
          Service_unavailable) in
  External_activity_capture.webhook ~base_path:config.Workspace.base_path ~connection
    ~key:row.event_id ~at:row.observed_at Received;
  after_commit row;
  Ok {event_id=row.event_id;acceptance}

let offer ~config _row =
  match Patchbay_runtime.offer_webhook_sources ~config with
  | Ok () -> ()
  | Error error -> Log.Keeper.warn "accepted webhook remains pending: %s" (Patchbay_runtime.emit_error_to_string error)

let accept ~config ~installation_id ~binding_id ~headers ~body =
  let resolve () = B.resolve_inbound ~config ~installation_id ~binding_id in
  accept_resolved ~resolve ~after_commit:(offer ~config) ~config ~now:(Time_compat.now ()) ~headers ~body

let read_evidence ~config ~access ~event_id =
  S.evidence ~decode:Lane_webhook_wire.payload ~config ~access ~event_id
  |> Result.map (Option.map snd)

module For_testing = struct let accept = accept_resolved end
