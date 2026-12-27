open Result.Syntax
module B = Lane_webhook_binding
module S = Lane_webhook_ingress_store

type error =
  | Binding_not_found | Authentication_failed | Invalid_payload of string
  | Delivery_conflict | Declaration_changed | Service_unavailable
type receipt = { event_id : string; acceptance : S.acceptance; handoff : S.handoff }
type http_receipt =
  | Event_retained of receipt
  | Slack_acknowledged of receipt
  | Slack_ssl_check
  | Challenge_response of Yojson.Safe.t

let binding_error = function
  | B.Binding_unavailable | Direction_mismatch | Operator_authority_required | Owner_mismatch
  | Identity_unavailable | Authority_changed -> Binding_not_found
  | Invalid_signature | Protocol_mismatch -> Authentication_failed
  | Credential_unavailable | Configuration_unavailable | Identity_unread -> Service_unavailable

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

let admission_error ~base_path ~connection ~now = function
  | S.Conflicting_delivery ->
      record_rejection ~base_path ~connection ~now ~http_status:409
        External_activity.Delivery_conflict;
      Delivery_conflict
  | (Other_format _ | Storage_error _) as error ->
      Log.Keeper.warn "webhook receipt storage failed: %s" (S.error_to_string error);
      Service_unavailable

(* A retry was decided when it first arrived, so today's condition says nothing
   about it. *)
let arrival handoff (acceptance : S.acceptance) : External_activity.webhook =
  match acceptance, handoff with
  | Retained, S.Keep -> Kept
  | Retained, Offer | Already_retained _, (Offer | Keep) -> Received

(* A delivery the operator's condition does not ask for is kept as evidence and
   rings no cable. The log names the receipt, never the payload. *)
let handoff_of ~inbound ~payload =
  if Lane_webhook_condition.holds (B.deliver_when inbound) payload then S.Offer else S.Keep

(* The operator wrote [event_key] for this connection, so it names a delivery
   before an ID that the sender gave. A payload without one of its fields has
   no such name and is received as if there were no key. *)
let naming ~inbound ~(handoff : S.handoff) (received : Lane_webhook_wire.accepted) =
  match Option.bind (B.event_key inbound) (fun key -> Lane_webhook_event_key.name key received.payload) with
  | Some name ->
      (* A receipt that rang no cable must not suppress a later offer. *)
      let name = match handoff with Offer -> name | Keep -> name ^ " kept" in
      S.Sender (Lane_webhook_wire.Named name), S.Same_name
  | None -> S.Sender received.delivery, S.Same_bytes

(* The list of deliveries keeps a row longer than the inbox keeps the webhook.
   A name that comes back after its webhook was removed is another arrival and
   gets its own row. A repeat has the time of the first arrival, so it adds
   none and is counted on that row. *)
let list_arrival ~base_path ~connection ~now (row : S.row) (acceptance : S.acceptance) arrived =
  let count = match acceptance with Retained -> 1 | Already_retained { attempt } -> attempt in
  External_activity_capture.webhook ~base_path ~connection
    ~key:(Printf.sprintf "%s %h" row.event_id row.observed_at)
    ~at:row.observed_at ~receipt_id:row.event_id
    ~arrival:{ count; last_at = now; occurrence = Lane_webhook_activity.occurrence row } arrived

let report_kept ~(connection : B.connection) ~event_id = function
  | External_activity.Kept ->
      Log.Keeper.info "webhook %s/%s kept %s without delivery: deliver_when does not hold"
        connection.installation_id connection.binding_id event_id
  | Received | Rejected _ | Acknowledged _ | Not_dispatched | Unknown _ -> ()

let accept_resolved_http ~allow_challenge ~resolve ~after_commit ~config ~now ~headers ~body =
  let* selected = resolve () |> Result.map_error binding_error in
  let connection = B.inbound_connection selected in
  let base_path = config.Workspace.base_path in
  let* authenticated =
    match
      Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
        Lane_webhook_wire.authenticate_http ~inbound:selected ~now ~headers ~body)
    with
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
          let handoff = handoff_of ~inbound:selected ~payload:authenticated.payload in
          let source, repeat = naming ~inbound:selected ~handoff authenticated in
          let* row,acceptance = S.admit ~config ~origin ~observed_at:now ~handoff
              ~source ~repeat ~context:authenticated.context ~body
            |> Result.map_error (admission_error ~base_path ~connection ~now) in
          let arrived = arrival handoff acceptance in
          list_arrival ~base_path ~connection ~now row acceptance arrived;
          report_kept ~connection ~event_id:row.event_id arrived;
          after_commit row;
          let receipt = {event_id=row.event_id;acceptance;handoff} in
          if Lane_webhook_wire.slack_form ~protocol:connection.protocol ~body
          then Ok (Slack_acknowledged receipt)
          else Ok (Event_retained receipt)

let offer ~config _row = Patchbay_kept_sources.offer_webhook_sources ~config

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
  (* The masc and CloudEvents bodies must carry an ID to be readable as
     what they are. It labels the body only: the stored row is a test
     signal, which keeps no delivery. *)
  let body_id = Random_id.uuid_v7 () in
  let* wire_json =
    match connection.protocol with
    | Lane_webhook_config.Discord_v1 -> Error Authentication_failed
    | Masc_v1 -> Ok (`Assoc ["delivery_id", `String body_id; "payload", payload])
    | Cloudevents_v1 | Cloudevents_hmac_v1 ->
        Ok (`Assoc ["specversion",`String "1.0";"id",`String body_id;
                    "source",`String "urn:masc:operator";"type",`String "masc.webhook.test";"data",payload])
    | Standard_v1 | Github_v1 | Stripe_v1 | Slack_v1 | Linear_v1 | Vercel_v1 | Hmac_sha256_v1 | Bearer_v1 ->
        Ok payload
  in
  let body = Yojson.Safe.to_string wire_json in
  (* A test signal comes from masc, so it names no GitHub event. *)
  let* context, condition_payload = match connection.protocol with
    | Cloudevents_v1 | Cloudevents_hmac_v1 ->
        Lane_webhook_cloudevent.decode ~allow_binary:false
          ~headers:["Content-Type","application/cloudevents+json"] ~body
        |> Result.map (fun (context,event) -> Lane_webhook_wire.Cloud_event context,event)
        |> Result.map_error (fun reason -> Invalid_payload reason)
    | Masc_v1 | Standard_v1 | Github_v1 | Stripe_v1 | Slack_v1 | Discord_v1
    | Linear_v1 | Hmac_sha256_v1 | Vercel_v1 | Bearer_v1 ->
        Ok (Lane_webhook_wire.Plain,payload)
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
    let handoff = handoff_of ~inbound:selected ~payload:condition_payload in
    let* row, acceptance =
      S.admit ~config ~origin ~observed_at:now ~source:S.Test_signal ~repeat:S.Same_bytes ~context ~handoff ~body
      |> Result.map_error (admission_error ~base_path ~connection ~now)
    in
    let arrived = arrival handoff acceptance in
    list_arrival ~base_path ~connection ~now row acceptance arrived;
    report_kept ~connection ~event_id:row.event_id arrived;
    offer ~config row;
    Ok { event_id = row.event_id; acceptance; handoff }

let read_evidence ~config ~access ~event_id =
  S.evidence ~decode:Lane_webhook_wire.payload ~config ~access ~event_id
  |> Result.map (Option.map snd)
  |> Result.map_error S.body_unread_to_string
