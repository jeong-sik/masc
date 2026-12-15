open Result.Syntax
module B = Lane_webhook_binding
module S = Lane_webhook_ingress_store

type error =
  | Binding_not_found | Authentication_failed | Invalid_payload of string
  | Delivery_conflict | Declaration_changed | Service_unavailable
type receipt = { event_id : string; acceptance : S.acceptance }
type http_receipt =
  | Event_retained of receipt
  | Slack_acknowledged of receipt
  | Slack_ssl_check
  | Challenge_response of Yojson.Safe.t

let binding_error = function
  | B.Binding_unavailable | Direction_mismatch | Operator_authority_required | Owner_mismatch
  | Identity_unavailable | Authority_changed -> Binding_not_found
  | Invalid_signature | Protocol_mismatch -> Authentication_failed
  | Credential_unavailable | Configuration_unavailable -> Service_unavailable

let rejection_dedup_mutex = Stdlib.Mutex.create ()
let rejection_dedup : (string, int64) Hashtbl.t = Hashtbl.create 64
let rejection_dedup_max_entries = 256

let should_emit_rejection ~dedup_key ~bucket =
  Stdlib.Mutex.protect rejection_dedup_mutex (fun () ->
    match Hashtbl.find_opt rejection_dedup dedup_key with
    | Some prev when Int64.equal prev bucket -> false
    | Some _ | None ->
        if Hashtbl.length rejection_dedup >= rejection_dedup_max_entries then
          Hashtbl.clear rejection_dedup;
        Hashtbl.replace rejection_dedup dedup_key bucket;
        true)

let record_rejection ~base_path ~(connection : B.connection) ~now ~http_status detail =
  (* Deduplicate rejected attempts per 10-second bucket in memory AND in SQLite
     so unauthenticated floods never saturate the activity queue or grow disk. *)
  let scaled = now /. 10. in
  let bucket =
    if Float.is_finite scaled && scaled >= 0. && scaled < Int64.to_float Int64.max_int
    then Int64.of_float (Float.floor scaled)
    else 0L
  in
  let code = External_activity.detail_code_to_string detail in
  let dedup_key =
    String.concat "\000" [base_path; connection.installation_id; connection.binding_id; code]
  in
  if should_emit_rejection ~dedup_key ~bucket then
    let key = Printf.sprintf "rejected:%s:%Ld" code bucket in
    External_activity_capture.webhook ~base_path ~connection ~key ~at:now ~detail
      (External_activity.Rejected http_status)

let accept_resolved_http ~allow_challenge ~resolve ~after_commit ~config ~now ~headers ~body =
  let* selected = resolve () |> Result.map_error binding_error in
  let connection = B.inbound_connection selected in
  let base_path = config.Workspace.base_path in
  let* authenticated =
    match Lane_webhook_wire.authenticate_http ~inbound:selected ~now ~headers ~body with
    | Ok value -> Ok value
    | Error Lane_webhook_wire.Invalid_authentication ->
        record_rejection ~base_path ~connection ~now ~http_status:401
          External_activity.Signature_invalid;
        Error Authentication_failed
    | Error (Invalid_payload detail) ->
        record_rejection ~base_path ~connection ~now ~http_status:400
          External_activity.Payload_invalid;
        Error (Invalid_payload detail)
  in
  let* current = resolve () |> Result.map_error binding_error in
  let* () =
    match B.same_authority connection (B.inbound_connection current) with
    | Ok () -> Ok ()
    | Error err ->
        record_rejection ~base_path ~connection ~now ~http_status:404
          External_activity.Authority_changed;
        Error (binding_error err)
  in
  match authenticated with
  | Lane_webhook_wire.Slack_ssl_check when allow_challenge -> Ok Slack_ssl_check
  | Slack_ssl_check -> Error (Invalid_payload "unexpected Slack SSL check")
  | Delivery authenticated ->
      let challenge =
        if allow_challenge then
          Lane_webhook_wire.slack_challenge ~protocol:connection.protocol authenticated.payload
        else None in
      match challenge with
      | Some value -> Ok (Challenge_response (`Assoc ["challenge", `String value]))
      | None ->
          let origin : S.origin = {run_id=connection.run_id;installation_id=connection.installation_id;
            binding_id=connection.binding_id;output_id=B.output_id selected;identity=connection.identity;
            protocol=connection.protocol;principal_fingerprint=connection.principal_fingerprint;authority_revision=connection.authority_revision;
            configuration_revision=connection.configuration_revision} in
          (* A sender that names no delivery cannot be told apart from its
             own retry, so every such arrival is a delivery of its own. *)
          let delivery_id = match authenticated.delivery with
            | Lane_webhook_wire.Named id -> id
            | Unnamed -> "arrival:" ^ Random_id.uuid_v7 () in
          let* row,acceptance = S.admit ~config ~origin ~observed_at:now ~delivery_id
              ~cloud_event:authenticated.cloud_event ~body
            |> Result.map_error (function
              | S.Conflicting_delivery ->
                  record_rejection ~base_path ~connection ~now ~http_status:409
                    External_activity.Delivery_conflict;
                  Delivery_conflict
              | Storage_error detail ->
                  Log.Keeper.warn "webhook receipt storage failed: %s" detail;
                  Service_unavailable) in
          External_activity_capture.webhook ~base_path ~connection
            ~key:row.event_id ~at:row.observed_at ~receipt_id:row.event_id Received;
          after_commit row;
          let receipt = {event_id=row.event_id;acceptance} in
          if Lane_webhook_wire.slack_form ~protocol:connection.protocol ~body
          then Ok (Slack_acknowledged receipt)
          else Ok (Event_retained receipt)

let accept_resolved ~resolve ~after_commit ~config ~now ~headers ~body =
  match accept_resolved_http ~allow_challenge:false ~resolve ~after_commit ~config ~now ~headers ~body with
  | Ok (Event_retained receipt | Slack_acknowledged receipt) -> Ok receipt
  | Ok (Challenge_response _ | Slack_ssl_check) -> Error (Invalid_payload "unexpected challenge response")
  | Error _ as err -> err

let offer ~config _row = Patchbay_runtime.offer_webhook_sources ~config

let accept ~config ~installation_id ~binding_id ~headers ~body =
  let resolve () = B.resolve_inbound ~config ~installation_id ~binding_id in
  accept_resolved ~resolve ~after_commit:(offer ~config) ~config ~now:(Time_compat.now ()) ~headers ~body

let accept_http ~config ~installation_id ~binding_id ~headers ~body =
  let resolve () = B.resolve_inbound ~config ~installation_id ~binding_id in
  accept_resolved_http ~allow_challenge:true ~resolve ~after_commit:(offer ~config) ~config
    ~now:(Time_compat.now ()) ~headers ~body

let poke ~config ~installation_id ~binding_id ~expected_source_revision ~can_trigger_keeper ~payload =
  let* _ =
    Lane_addon_json.canonical payload
    |> Result.map_error (fun detail -> Invalid_payload detail)
  in
  let resolve () =
    match
      B.resolve_inbound_authorized ~config ~installation_id ~binding_id ~expected_source_revision
        ~allow_keeper:can_trigger_keeper
    with
    | Ok (`Authorized inbound) -> Ok inbound
    | Ok `Forbidden -> Error Authentication_failed
    | Ok `Declaration_changed -> Error Declaration_changed
    | Error err -> Error (binding_error err)
  in
  let* selected = resolve () in
  let connection = B.inbound_connection selected in
  let base_path = config.Workspace.base_path in
  let delivery_id = "poke:" ^ Random_id.uuid_v7 () in
  let* wire_json =
    match connection.protocol with
    | Lane_webhook_config.Discord_v1 -> Error Authentication_failed
    | Masc_v1 -> Ok (`Assoc ["delivery_id", `String delivery_id; "payload", payload])
    | Cloudevents_v1 | Cloudevents_hmac_v1 ->
        Ok (`Assoc ["specversion",`String "1.0";"id",`String delivery_id;
                    "source",`String "urn:masc:operator";"type",`String "masc.webhook.test";"data",payload])
    | Standard_v1 | Github_v1 | Stripe_v1 | Slack_v1 | Linear_v1 | Vercel_v1 | Hmac_sha256_v1 | Bearer_v1 ->
        Ok payload
  in
  let body = Yojson.Safe.to_string wire_json in
  let* delivery_id, cloud_event = match connection.protocol with
    | Cloudevents_v1 | Cloudevents_hmac_v1 ->
        Lane_webhook_cloudevent.decode ~allow_binary:false
          ~headers:["Content-Type","application/cloudevents+json"] ~body
        |> Result.map (fun (context,_) -> Lane_webhook_cloudevent.delivery_id context, Some context)
        |> Result.map_error (fun reason -> Invalid_payload reason)
    | Masc_v1 | Standard_v1 | Github_v1 | Stripe_v1 | Slack_v1 | Discord_v1
    | Linear_v1 | Hmac_sha256_v1 | Vercel_v1 | Bearer_v1 ->
        Ok (delivery_id, None)
  in
  let now = Time_compat.now () in
  if not (String.is_valid_utf_8 body) then begin
    record_rejection ~base_path ~connection ~now ~http_status:400
      External_activity.Payload_invalid;
    Error (Invalid_payload "webhook poke payload is not valid UTF-8")
  end else
    let* current = resolve () in
    let* () =
      match B.same_authority connection (B.inbound_connection current) with
      | Ok () -> Ok ()
      | Error err ->
          record_rejection ~base_path ~connection ~now ~http_status:404
            External_activity.Authority_changed;
          Error (binding_error err)
    in
    let origin : S.origin = {
      run_id = connection.run_id;
      installation_id = connection.installation_id;
      binding_id = connection.binding_id;
      output_id = B.output_id selected;
      identity = connection.identity;
      protocol = connection.protocol;
      principal_fingerprint = connection.principal_fingerprint;
      authority_revision = connection.authority_revision;
      configuration_revision = connection.configuration_revision;
    } in
    let* row, acceptance =
      S.admit ~config ~origin ~observed_at:now ~delivery_id ~cloud_event ~body
      |> Result.map_error (function
        | S.Conflicting_delivery ->
            record_rejection ~base_path ~connection ~now ~http_status:409
              External_activity.Delivery_conflict;
            Delivery_conflict
        | Storage_error detail ->
            Log.Keeper.warn "webhook receipt storage failed: %s" detail;
            Service_unavailable)
    in
    External_activity_capture.webhook ~base_path ~connection
      ~key:row.event_id ~at:row.observed_at ~receipt_id:row.event_id Received;
    offer ~config row;
    Ok ({ event_id = row.event_id; acceptance }, delivery_id)

let read_evidence ~config ~access ~event_id =
  S.evidence ~decode:Lane_webhook_wire.payload ~config ~access ~event_id
  |> Result.map (Option.map snd)

module For_testing = struct let accept = accept_resolved end
