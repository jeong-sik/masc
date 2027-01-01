open Result.Syntax
module C = Lane_webhook_config

type identity = C.identity = Keeper of string | Installation
type connection = {
  run_id : string; installation_id : string; binding_id : string; identity : identity; principal_fingerprint : string;
  protocol : C.protocol; timestamp_tolerance_seconds : int option;
  authority_revision : string; configuration_revision : string;
}
type inbound = { connection : connection; output : string; deliver_when : Lane_webhook_condition.t;
  event_key : Lane_webhook_event_key.t option; key : string }
type outbound = { connection : connection; action : string; url : string; key : string }
let inbound_connection (x:inbound) = x.connection
let outbound_connection (x:outbound) = x.connection
let output_id x = x.output
let deliver_when (x:inbound) = x.deliver_when
let event_key (x:inbound) = x.event_key
let action_id x = x.action
let destination x = x.url
let identity_to_json = C.identity_to_json

type error = Configuration_unavailable | Binding_unavailable | Direction_mismatch
  | Operator_authority_required | Owner_mismatch | Identity_unavailable | Identity_unread
  | Credential_unavailable | Invalid_signature | Authority_changed | Protocol_mismatch
let error_to_string = function
  | Configuration_unavailable -> "webhook configuration unavailable"
  | Binding_unavailable -> "webhook connection unavailable"
  | Direction_mismatch -> "webhook connection direction mismatch"
  | Operator_authority_required -> "webhook requires operator-owned installation configuration"
  | Owner_mismatch -> "webhook identity does not own this installation"
  | Identity_unavailable -> "webhook identity unavailable"
  | Identity_unread -> Keeper_connection_subject.(no_principal_to_string Authorization_unread)
  | Credential_unavailable -> "webhook credential unavailable"
  | Invalid_signature -> "invalid webhook signature"
  | Authority_changed -> "webhook connection authority changed"
  | Protocol_mismatch -> "webhook signature protocol mismatch"
let same_authority a b =
  if String.equal a.authority_revision b.authority_revision then Ok () else Error Authority_changed
let digest json = Agent_core_sha256.hex (Yojson.Safe.to_string (Yojson.Safe.sort json))
let installation_secret_path ~base_path ~(declaration:Lane_addon_config.declaration) (item:C.t) =
  let ownership_root = Filename.concat (Common.masc_dir_from_base_path ~base_path) Keeper_secret_projection.secrets_dirname in
  let parts = [Common.webhook_installation_keys_dirname;declaration.id;item.id;item.secret_name] in
  ownership_root,List.fold_left Filename.concat ownership_root parts
let read_secret ~ownership_root ~path =
  Fs_compat.load_owned_regular_file_with_snapshot ~owner_uid:(Unix.geteuid ()) ~single_link:true ~ownership_root path
  |> Result.map (Option.map (fun (row:Fs_compat.owned_regular_file_contents) -> row.content))
  |> Result.map_error Fs_compat.owned_regular_file_read_error_to_string
let read_key ~base_path ~subject declaration (item:C.t) = match item.identity with
  | Keeper _ -> Lane_webhook_grant.read ~base_path ~subject ~declaration ~connection:item
  | Installation ->
      let ownership_root,path = installation_secret_path ~base_path ~declaration item in
      (match read_secret ~ownership_root ~path with Ok (Some value) -> Ok value
       | Ok None | Error _ -> Error "webhook credential unavailable")
let selected (d:Lane_addon_config.declaration) binding_id =
  if not d.enabled then Error Binding_unavailable else
  match List.find_opt (fun (item:C.t) -> String.equal item.id binding_id) d.webhooks with
  | None -> Error Binding_unavailable | Some item -> Ok item
let materialize ~declaration:(d:Lane_addon_config.declaration) ~owner ~principal ~read_key item =
  let* () = match d.authority with
    | Lane_addon_config.Operator_marked -> Ok () | Unmarked -> Error Operator_authority_required in
  let* owner = Result.map_error (fun _ -> Identity_unavailable) owner in
  let* () = match item.C.identity,owner with
    | Keeper expected,Some actual when String.equal expected actual -> Ok ()
    | Keeper _,(Some _ | None) -> Error Owner_mismatch
    | Installation,None -> Ok ()
    | Installation,Some _ -> Error Owner_mismatch in
  let* principal = principal item.identity in
  let* encoded_key = read_key ~subject:(digest principal) d item |> Result.map_error (fun _ -> Credential_unavailable) in
  let* key = Lane_webhook_grant.decode_key item.protocol encoded_key
      |> Result.map_error (fun _ -> Credential_unavailable) in
  let owner = Option.fold ~none:`Null ~some:(fun value -> `String value) owner in
  let authority_revision = digest (`Assoc ["run",`String d.run_id;"installation",`String d.id;
      "configuration_revision",`String d.revision;"connection",C.to_json item;"principal",principal;"owner",owner;
      "credential_revision",`String (Agent_core_sha256.hex key)]) in
  let connection = {run_id=d.run_id;installation_id=d.id;binding_id=item.id;identity=item.identity;principal_fingerprint=digest principal;
      protocol=item.protocol;timestamp_tolerance_seconds=item.timestamp_tolerance_seconds;
      authority_revision;configuration_revision=d.revision} in
  Ok (connection,key)
let make_inbound_authorized ~allow_keeper ~declaration ~owner ~principal ~read_key ~binding_id =
  let* item = selected declaration binding_id in
  match item.direction with
  | Outbound _ -> Error Direction_mismatch
  | Inbound {output_id} ->
    (match item.identity with
     | Keeper name when not (allow_keeper name) -> Ok `Forbidden
     | Installation | Keeper _ ->
       let+ connection,key = materialize ~declaration ~owner ~principal ~read_key item in
       `Authorized {connection;output=output_id;deliver_when=item.deliver_when;
                    event_key=item.event_key;key})
let make_inbound ~declaration ~owner ~principal ~read_key ~binding_id =
  let* resolved = make_inbound_authorized ~allow_keeper:(fun _ -> true)
      ~declaration ~owner ~principal ~read_key ~binding_id in
  match resolved with
  | `Authorized inbound -> Ok inbound
  | `Forbidden -> Error Owner_mismatch
let make_outbound ~declaration ~owner ~principal ~read_key ~binding_id =
  let* item = selected declaration binding_id in
  match item.direction with
  | Inbound _ -> Error Direction_mismatch
  | Outbound {action_id;destination} ->
    let+ connection,key = materialize ~declaration ~owner ~principal ~read_key item in
    {connection;action=action_id;url=destination;key}
let operator_principal keeper = `Assoc ["kind",`String "operator_keeper";"keeper",`String keeper]
let no_identity = function
  | Keeper_connection_subject.Not_admitted -> Identity_unavailable
  | Authorization_unread -> Identity_unread
let principal = function
  | Installation -> Ok (`Assoc ["kind",`String "installation"])
  | Keeper keeper -> Keeper_connection_subject.principal_json keeper |> Result.map_error no_identity
let keeper_recipient_at_selection = Keeper_connection_subject.keeper_recipient_at_selection
let keeper_subject keeper = Keeper_connection_subject.keeper_subject keeper |> Result.map_error no_identity
let load ~config ~installation_id =
  let base_path = config.Workspace.base_path in
  let resolved = Config_dir_resolver.resolve_for_base_path ~base_path in
  let snapshot = Systhread_host.run ~label:"lane-webhook-declarations" (fun () ->
    Lane_addon_config.load ~packages:(Config_dir_resolver.packages_dir ~base_path) ~workspace:base_path
      ~directory:(Lane_addon_config.directory ~config_root:resolved.config_root.path)) in
  if not snapshot.complete then Error Configuration_unavailable else
  match List.filter (fun (d:Lane_addon_config.declaration) -> String.equal d.id installation_id) snapshot.declarations with
  | [d] when d.enabled -> Ok d
  | [] | [_] | _::_::_ -> Error Binding_unavailable
let owner ~config (d:Lane_addon_config.declaration) =
  Lane_addon_installation_keeper.installation_keeper_owner_at_revision ~config ~installation_id:d.id ~run_id:d.run_id ~configuration_revision:d.revision
let resolve_inbound ~config ~installation_id ~binding_id =
  let* declaration = load ~config ~installation_id in
  make_inbound ~declaration ~owner:(owner ~config declaration) ~principal ~read_key:(read_key ~base_path:config.base_path) ~binding_id

let retained_fork ~config ~installation_id ~binding_id ~authority_revision ~output_id =
  let* declaration = load ~config ~installation_id in
  let* item = selected declaration binding_id in
  match item.direction, item.fork with
  | Outbound _, _ -> Error Direction_mismatch
  | Inbound line, _ when not (String.equal output_id line.output_id) -> Error Authority_changed
  | Inbound _, None -> Ok None
  | Inbound _, Some role ->
    (* An arriving HTTP request needs an active installation. Here the
       receipt already names the issuing configuration. Do not turn a
       temporary worker outage into a withdrawal of an invitation. *)
    let owner = Lane_addon_installation_keeper.installation_keeper_owner_now ~config ~installation_id in
    let* connection, _ = Systhread_host.run ~label:"webhook-private-line" (fun () ->
      materialize ~declaration ~owner ~principal
        ~read_key:(read_key ~base_path:config.base_path) item) in
    if String.equal connection.authority_revision authority_revision
    then Ok (Some role)
    else Error Authority_changed

type turn_input = Whole_body | Project of Lane_webhook_turn_context.t
type turn_policy =
  | Evidence_only
  | Inline of { authority_revision : string; input : turn_input }

let resolve_turn_policy ~config ~installation_id ~binding_id =
  let* declaration = load ~config ~installation_id in
  let* item = selected declaration binding_id in
  let inline input =
    let+ connection, _ = materialize ~declaration ~owner:(owner ~config declaration)
        ~principal ~read_key:(read_key ~base_path:config.base_path) item in
    Inline {authority_revision = connection.authority_revision; input} in
  match item.direction, item.turn_context, item.protocol with
  | Outbound _, _, _ -> Error Direction_mismatch
  | Inbound _, Some context, _ -> inline (Project context)
  | Inbound _, None, Masc_v1 -> inline Whole_body
  | Inbound _, None, (Standard_v1 | Github_v1 | Stripe_v1 | Slack_v1 | Discord_v1 | Linear_v1
                    | Vercel_v1 | Cloudevents_v1 | Cloudevents_hmac_v1 | Hmac_sha256_v1 | Bearer_v1) ->
      Ok Evidence_only

let resolve_inbound_authorized ~config ~installation_id ~binding_id ~expected_source_revision ~allow_keeper =
  let* declaration = load ~config ~installation_id in
  match expected_source_revision with
  | Some revision when not (Agent_core_sha256.equal revision declaration.source_revision) ->
      Ok `Declaration_changed
  | None | Some _ ->
      let+ resolved =
        make_inbound_authorized ~allow_keeper ~declaration ~owner:(owner ~config declaration)
          ~principal ~read_key:(read_key ~base_path:config.base_path) ~binding_id
      in
      match resolved with
      | `Forbidden -> `Forbidden
      | `Authorized inbound -> `Authorized inbound
let read_inbound_secret_for_remote_registration
    ~config ~installation_id ~binding_id ~expected_source_revision ~allow_keeper =
  let+ resolved =
    resolve_inbound_authorized ~config ~installation_id ~binding_id
      ~expected_source_revision:(Some expected_source_revision) ~allow_keeper
  in
  match resolved with
  | `Declaration_changed -> `Declaration_changed
  | `Forbidden -> `Forbidden
  | `Authorized inbound -> `Authorized (inbound, inbound.key)
let resolve_outbound ~config ~installation_id ~binding_id =
  let* declaration = load ~config ~installation_id in
  make_outbound ~declaration ~owner:(owner ~config declaration) ~principal ~read_key:(read_key ~base_path:config.base_path) ~binding_id
let find_outbound ~config ~run_id ~installation_id ~action_id =
  let* declaration = load ~config ~installation_id in
  if not (String.equal run_id declaration.run_id) then Error Owner_mismatch else
  match List.find_opt (fun (item:C.t) -> match item.direction with
    | Inbound _ -> false | Outbound port -> String.equal port.action_id action_id) declaration.webhooks with
  | None -> Ok (Lane_addon_action_dispatch.Package_at_revision declaration.revision)
  | Some item ->
    let+ value = make_outbound ~declaration ~owner:(owner ~config declaration)
        ~principal ~read_key:(read_key ~base_path:config.base_path) ~binding_id:item.id in
    Lane_addon_action_dispatch.Host_webhook value
let provision ~mode ~config ~caller ~keeper ~installation_id ~binding_id ~expected_source_revision ~key =
  let* declaration = load ~config ~installation_id |> Result.map_error (fun _ -> Lane_webhook_grant.Connection_denied) in
  let* existing = Lane_addon_installation_keeper.installation_keeper_owner_for_provision ~config ~installation_id
      |> Result.map_error (fun _ -> Lane_webhook_grant.Connection_denied) in
  let* () = match existing with
    | Some owner when String.equal owner keeper -> Ok ()
    | Some _ -> Error Lane_webhook_grant.Connection_denied
    | None ->
        (match Lane_addon_sources.parse declaration.binding with
         | Ok [] -> Ok () | Ok (_::_) | Error _ -> Error Lane_webhook_grant.Connection_denied) in
  Lane_webhook_grant.provision ~mode ~config ~caller ~keeper ~declaration ~binding_id ~expected_source_revision ~key
type credential_status =
  | Status_ready
  | Status_missing
  | Status_needs_reapproval
  | Status_invalid_key
  | Status_identity_unavailable
  | Status_operator_authority_required
  | Status_declaration_disabled
  | Status_storage_unavailable
let credential_status_to_string = function
  | Status_ready -> "ready"
  | Status_missing -> "missing"
  | Status_needs_reapproval -> "needs_reapproval"
  | Status_invalid_key -> "invalid_key"
  | Status_identity_unavailable -> "identity_unavailable"
  | Status_operator_authority_required -> "operator_authority_required"
  | Status_declaration_disabled -> "declaration_disabled"
  | Status_storage_unavailable -> "storage_unavailable"
let inspect_connection ~base_path ~(declaration : Lane_addon_config.declaration) (item : C.t) =
  if not declaration.enabled then Status_declaration_disabled
  else match declaration.authority with
  | Lane_addon_config.Unmarked -> Status_operator_authority_required
  | Operator_marked ->
      (match item.identity with
       | Keeper _ ->
           (match Lane_webhook_grant.inspect ~base_path ~declaration ~connection:item with
            | Grant_ready -> Status_ready
            | Grant_missing -> Status_missing
            | Grant_needs_reapproval -> Status_needs_reapproval
            | Grant_invalid_key -> Status_invalid_key
            | Grant_identity_unavailable -> Status_identity_unavailable
            | Grant_storage_unavailable -> Status_storage_unavailable)
       | Installation ->
           let ownership_root, path = installation_secret_path ~base_path ~declaration item in
           (match read_secret ~ownership_root ~path with
            | Error _ -> Status_storage_unavailable
            | Ok None -> Status_missing
            | Ok (Some raw) ->
                (match Lane_webhook_grant.decode_key item.protocol raw with
                 | Ok _ -> Status_ready
                 | Error _ -> Status_invalid_key)))
let provision_installation ~mode ~config ~installation_id ~binding_id ~expected_source_revision ~key =
  let* declaration = load ~config ~installation_id |> Result.map_error (fun _ -> Lane_webhook_grant.Connection_denied) in
  let* existing = Lane_addon_installation_keeper.installation_keeper_owner_for_provision ~config ~installation_id
      |> Result.map_error (fun _ -> Lane_webhook_grant.Connection_denied) in
  let* () = match existing with
    | None -> Ok ()
    | Some _ -> Error Lane_webhook_grant.Connection_denied in
  let* () = if Agent_core_sha256.equal expected_source_revision declaration.source_revision
    then Ok () else Error Lane_webhook_grant.Declaration_changed in
  let* () = match declaration.authority with
    | Lane_addon_config.Operator_marked when declaration.enabled -> Ok ()
    | Operator_marked | Unmarked -> Error Lane_webhook_grant.Connection_denied in
  let* connection = match List.find_opt (fun (c : C.t) -> String.equal c.id binding_id) declaration.webhooks with
    | Some ({ identity = Installation; _ } as c) -> Ok c
    | Some { identity = Keeper _; _ } | None -> Error Lane_webhook_grant.Connection_denied in
  let* _ = Lane_webhook_grant.decode_key connection.protocol key
    |> Result.map_error (fun detail -> Lane_webhook_grant.Invalid_key detail) in
  let base_path = config.Workspace.base_path in
  let ownership_root, file = installation_secret_path ~base_path ~declaration connection in
  let masc = Common.masc_dir_from_base_path ~base_path in
  let webhooks_root = Filename.concat ownership_root Common.webhook_installation_keys_dirname in
  let install_dir = Filename.concat webhooks_root declaration.id in
  let binding_dir = Filename.concat install_dir connection.id in
  let* () = Lane_webhook_grant.ensure_parent_directory masc in
  let directories = [ ownership_root; webhooks_root; install_dir; binding_dir ] in
  let* () = List.fold_left (fun prior dir ->
    let* () = prior in Lane_webhook_grant.ensure_directory dir) (Ok ()) directories in
  Lane_webhook_grant.publish_credential ~mode ~ownership_root ~file key
let raw_mac ~key ~message = Digestif.SHA256.(to_raw_string (hmac_string ~key message))
let hex_hmac ~key ~message = Digestif.SHA256.(to_hex (hmac_string ~key message))
let is_hex_64 value =
  String.length value = 64 && String.for_all (function
    | '0'..'9' | 'a'..'f' | 'A'..'F' -> true | _ -> false) value
let verify_mac (value:inbound) ~message ~mac = Eqaf.equal (raw_mac ~key:value.key ~message) mac
let verify_hex_mac (value:inbound) ~message ~hex =
  is_hex_64 hex && Eqaf.equal (hex_hmac ~key:value.key ~message) (String.lowercase_ascii hex)
let verify_vercel (value:inbound) ~message ~hex =
  value.connection.protocol = C.Vercel_v1
  && String.length hex = 2 * Digestif.SHA1.digest_size
  && Eqaf.equal Digestif.SHA1.(to_hex (hmac_string ~key:value.key message)) (String.lowercase_ascii hex)
let verify_token (value:inbound) ~candidate = Eqaf.equal value.key candidate
let mac (value:outbound) ~message = raw_mac ~key:value.key ~message
let hex_mac (value:outbound) ~message = hex_hmac ~key:value.key ~message
let bearer_headers (value:outbound) = match value.connection.protocol with
  | C.Bearer_v1 -> Ok ["Authorization", "Bearer " ^ value.key; "X-Webhook-Token", value.key]
  | Standard_v1 | Masc_v1 | Github_v1 | Stripe_v1 | Slack_v1 | Discord_v1 | Linear_v1 | Vercel_v1 | Cloudevents_v1 | Cloudevents_hmac_v1 | Hmac_sha256_v1 ->
      Error Protocol_mismatch
let authenticate (value:inbound) ~body ~signature =
  let expected = "sha256=" ^ hex_hmac ~key:value.key ~message:body in
  match value.connection.protocol with
  | C.Masc_v1 -> if Eqaf.equal expected signature then Ok () else Error Invalid_signature
  | Standard_v1 | Github_v1 | Stripe_v1 | Slack_v1 | Discord_v1 | Linear_v1 | Vercel_v1 | Cloudevents_v1 | Cloudevents_hmac_v1 | Hmac_sha256_v1 | Bearer_v1 ->
      Error Protocol_mismatch
let sign (value:outbound) ~body = match value.connection.protocol with
  | C.Masc_v1 -> Ok ("sha256=" ^ hex_hmac ~key:value.key ~message:body)
  | Standard_v1 | Github_v1 | Stripe_v1 | Slack_v1 | Discord_v1 | Linear_v1 | Vercel_v1 | Cloudevents_v1 | Cloudevents_hmac_v1 | Hmac_sha256_v1 | Bearer_v1 ->
      Error Protocol_mismatch
module For_testing = struct
  let read_secret = read_secret
  let principal ~keeper_admitted identity = match identity with
    | Installation -> Ok (identity_to_json identity)
    | Keeper keeper -> if keeper_admitted then Ok (operator_principal keeper) else Error Identity_unavailable
  let fixture_reader ~read_secret ~base_path ~subject:_ declaration connection =
    let ownership_root,path = installation_secret_path ~base_path ~declaration connection in
    match read_secret ~ownership_root ~path with Ok (Some key) -> Ok key | Ok None | Error _ -> Error "fixture key unavailable"
  let resolve_inbound ~declaration ~owner ~keeper_admitted ~read_secret ~base_path ~binding_id =
    make_inbound ~declaration ~owner ~principal:(principal ~keeper_admitted)
      ~read_key:(fixture_reader ~read_secret ~base_path) ~binding_id
  let resolve_outbound ~declaration ~owner ~keeper_admitted ~read_secret ~base_path ~binding_id =
    make_outbound ~declaration ~owner ~principal:(principal ~keeper_admitted)
      ~read_key:(fixture_reader ~read_secret ~base_path) ~binding_id
end
