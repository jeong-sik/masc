open Result.Syntax
module C = Lane_webhook_config

type identity = C.identity = Keeper of string | Installation
type connection = {
  run_id : string; installation_id : string; binding_id : string; identity : identity; principal_fingerprint : string;
  protocol : C.protocol; timestamp_tolerance_seconds : int option;
  authority_revision : string; configuration_revision : string;
}
type inbound = { connection : connection; output : string; key : string }
type outbound = { connection : connection; action : string; url : string; key : string }
let inbound_connection (x:inbound) = x.connection
let outbound_connection (x:outbound) = x.connection
let output_id x = x.output
let action_id x = x.action
let destination x = x.url
let identity_to_json = C.identity_to_json
let signature_header = "X-MASC-Signature"

type error = Configuration_unavailable | Binding_unavailable | Direction_mismatch
  | Operator_authority_required | Owner_mismatch | Identity_unavailable
  | Credential_unavailable | Invalid_signature | Authority_changed | Protocol_mismatch
let error_to_string = function
  | Configuration_unavailable -> "webhook configuration unavailable"
  | Binding_unavailable -> "webhook connection unavailable"
  | Direction_mismatch -> "webhook connection direction mismatch"
  | Operator_authority_required -> "webhook requires operator-owned installation configuration"
  | Owner_mismatch -> "webhook identity does not own this installation"
  | Identity_unavailable -> "webhook identity unavailable"
  | Credential_unavailable -> "webhook credential unavailable"
  | Invalid_signature -> "invalid webhook signature"
  | Authority_changed -> "webhook connection authority changed"
  | Protocol_mismatch -> "webhook signature protocol mismatch"
let same_authority a b =
  if String.equal a.authority_revision b.authority_revision then Ok () else Error Authority_changed
let digest json = Agent_core_sha256.(to_hex (digest_string (Yojson.Safe.to_string (Yojson.Safe.sort json))))
let safe_component value =
  value<>"" && value<>"." && value<>".." && String.for_all (function
    | 'a'..'z' | 'A'..'Z' | '0'..'9' | '-' | '_' | '.' -> true | _ -> false) value
let secret_path ~base_path ~(declaration:Lane_addon_config.declaration) (item:C.t) =
  let ownership_root,parts = match item.identity with
    | Keeper keeper -> Keeper_secret_projection.secret_root ~base_path ~keeper_name:keeper,
        ["files";"webhooks";declaration.id;item.id;item.secret_name]
    | Installation -> Filename.concat (Common.masc_dir_from_base_path ~base_path) Keeper_secret_projection.secrets_dirname,
        ["lane-webhooks";declaration.id;item.id;item.secret_name] in
  ownership_root,List.fold_left Filename.concat ownership_root parts
let read_secret ~ownership_root ~path =
  Fs_compat.load_owned_regular_file_with_snapshot ~owner_uid:(Unix.geteuid ()) ~single_link:true ~ownership_root path
  |> Result.map (Option.map (fun (row:Fs_compat.owned_regular_file_contents) -> row.content))
  |> Result.map_error Fs_compat.owned_regular_file_read_error_to_string
(* Standard Webhooks 1.0 symmetric signing keys are 192–512 bits.
   https://github.com/standard-webhooks/standard-webhooks/blob/main/spec/standard-webhooks.md *)
let standard_min_key_bytes = 24
let standard_max_key_bytes = 64
let selected (d:Lane_addon_config.declaration) binding_id =
  if not d.enabled || not (safe_component d.id) then Error Binding_unavailable else
  match List.find_opt (fun (item:C.t) -> String.equal item.id binding_id) d.webhooks with
  | None -> Error Binding_unavailable | Some item -> Ok item
let materialize ~declaration:(d:Lane_addon_config.declaration) ~owner ~principal ~read_secret ~base_path item =
  let* () = match d.authority with
    | Lane_addon_config.Operator_marked -> Ok () | Unmarked -> Error Operator_authority_required in
  let* owner = Result.map_error (fun _ -> Identity_unavailable) owner in
  let* () = match item.C.identity,owner with
    | Keeper expected,Some actual when String.equal expected actual -> Ok ()
    | Keeper _,(Some _ | None) -> Error Owner_mismatch
    | Installation,None -> Ok ()
    | Installation,Some _ -> Error Owner_mismatch in
  let* principal = principal item.identity in
  let ownership_root,path = secret_path ~base_path ~declaration:d item in
  let* key = match read_secret ~ownership_root ~path with
    | Ok (Some key) when key<>"" -> Ok key
    | Ok (Some _ | None) | Error _ -> Error Credential_unavailable in
  let* key = match item.protocol with
    | C.Masc_v1 -> Ok key
    | Standard_v1 ->
        let text = Keeper_secret_projection.strip_one_final_newline key in
        (match String.split_on_char '_' text with
         | ["whsec";encoded] ->
             (match Base64.decode encoded with
              | Ok decoded when String.length decoded >= standard_min_key_bytes
                  && String.length decoded <= standard_max_key_bytes
                  && String.equal (Base64.encode_string decoded) encoded -> Ok decoded
              | Ok _ | Error _ -> Error Credential_unavailable)
         | _ -> Error Credential_unavailable) in
  let owner = Option.fold ~none:`Null ~some:(fun value -> `String value) owner in
  let authority_revision = digest (`Assoc ["run",`String d.run_id;"installation",`String d.id;
      "configuration_revision",`String d.revision;"connection",C.to_json item;"principal",principal;"owner",owner;
      "credential_revision",`String Agent_core_sha256.(to_hex (digest_string key))]) in
  let connection = {run_id=d.run_id;installation_id=d.id;binding_id=item.id;identity=item.identity;principal_fingerprint=digest principal;
      protocol=item.protocol;timestamp_tolerance_seconds=item.timestamp_tolerance_seconds;
      authority_revision;configuration_revision=d.revision} in
  Ok (connection,key)
let make_inbound ~declaration ~owner ~principal ~read_secret ~base_path ~binding_id =
  let* item = selected declaration binding_id in
  match item.direction with
  | Outbound _ -> Error Direction_mismatch
  | Inbound {output_id} ->
    let+ connection,key = materialize ~declaration ~owner ~principal ~read_secret ~base_path item in
    {connection;output=output_id;key}
let make_outbound ~declaration ~owner ~principal ~read_secret ~base_path ~binding_id =
  let* item = selected declaration binding_id in
  match item.direction with
  | Inbound _ -> Error Direction_mismatch
  | Outbound {action_id;destination} ->
    let+ connection,key = materialize ~declaration ~owner ~principal ~read_secret ~base_path item in
    {connection;action=action_id;url=destination;key}
let operator_principal keeper = `Assoc ["kind",`String "operator_keeper";"keeper",`String keeper]
let principal = function
  | Installation -> Ok (`Assoc ["kind",`String "installation"])
  | Keeper keeper -> match Runtime_account_access.engine_keeper_admission keeper with
    | Registered_operator_keeper -> Ok (operator_principal keeper)
    | Active_person_keeper {owner;keeper_id;runtime_assigned=_} ->
        Ok (`Assoc ["kind",`String "person_keeper";"keeper",`String keeper;
            "owner",`String (Authz_types.User_id.to_string owner);
            "keeper_id",`String (Authz_types.Keeper_id.to_string keeper_id)])
    | Owner_disabled _ | Unregistered_keeper | Authz_uncertain -> Error Identity_unavailable
let keeper_subject keeper = Result.map digest (principal (Keeper keeper))
let load ~config ~installation_id =
  let base_path = config.Workspace.base_path in
  let resolved = Config_dir_resolver.resolve_for_base_path ~base_path in
  let* () = match resolved.status with
    | Config_dir_resolver.Invalid_env_status -> Error Configuration_unavailable
    | Ready | Warn | Missing_status -> Ok () in
  let snapshot = Lane_addon_config.load ~packages:(Config_dir_resolver.packages_dir ~base_path) ~workspace:base_path
      ~directory:(Lane_addon_config.directory ~config_root:resolved.config_root.path) in
  if not snapshot.complete then Error Configuration_unavailable else
  match List.filter (fun (d:Lane_addon_config.declaration) -> String.equal d.id installation_id) snapshot.declarations with
  | [d] when d.enabled -> Ok d
  | [] | [_] | _::_::_ -> Error Binding_unavailable
let owner ~config (d:Lane_addon_config.declaration) =
  Lane_addon_runtime.installation_keeper_owner_at_revision ~config ~installation_id:d.id ~run_id:d.run_id ~configuration_revision:d.revision
let resolve_inbound ~config ~installation_id ~binding_id =
  let* declaration = load ~config ~installation_id in
  make_inbound ~declaration ~owner:(owner ~config declaration) ~principal ~read_secret ~base_path:config.base_path ~binding_id
let resolve_outbound ~config ~installation_id ~binding_id =
  let* declaration = load ~config ~installation_id in
  make_outbound ~declaration ~owner:(owner ~config declaration) ~principal ~read_secret ~base_path:config.base_path ~binding_id
let find_outbound ~config ~run_id ~installation_id ~action_id =
  let* declaration = load ~config ~installation_id in
  if not (String.equal run_id declaration.run_id) then Error Owner_mismatch else
  match List.find_opt (fun (item:C.t) -> match item.direction with
    | Inbound _ -> false | Outbound port -> String.equal port.action_id action_id) declaration.webhooks with
  | None -> Ok None
  | Some item ->
    let+ value = make_outbound ~declaration ~owner:(owner ~config declaration) ~principal ~read_secret
        ~base_path:config.base_path ~binding_id:item.id in Some value
let raw_mac ~key ~message = Digestif.SHA256.(to_raw_string (hmac_string ~key message))
let verify_mac (value:inbound) ~message ~mac = Eqaf.equal (raw_mac ~key:value.key ~message) mac
let mac (value:outbound) ~message = raw_mac ~key:value.key ~message
let authenticate (value:inbound) ~body ~signature =
  let expected = "sha256=" ^ Digestif.SHA256.(to_hex (hmac_string ~key:value.key body)) in
  match value.connection.protocol with
  | C.Masc_v1 -> if Eqaf.equal expected signature then Ok () else Error Invalid_signature
  | Standard_v1 -> Error Protocol_mismatch
let sign (value:outbound) ~body = match value.connection.protocol with
  | C.Masc_v1 -> Ok ("sha256=" ^ Digestif.SHA256.(to_hex (hmac_string ~key:value.key body)))
  | Standard_v1 -> Error Protocol_mismatch
module For_testing = struct
  let read_secret = read_secret
  let principal ~keeper_admitted identity = match identity with
    | Installation -> Ok (identity_to_json identity)
    | Keeper keeper -> if keeper_admitted then Ok (operator_principal keeper) else Error Identity_unavailable
  let resolve_inbound ~declaration ~owner ~keeper_admitted ~read_secret ~base_path ~binding_id =
    make_inbound ~declaration ~owner ~principal:(principal ~keeper_admitted) ~read_secret ~base_path ~binding_id
  let resolve_outbound ~declaration ~owner ~keeper_admitted ~read_secret ~base_path ~binding_id =
    make_outbound ~declaration ~owner ~principal:(principal ~keeper_admitted) ~read_secret ~base_path ~binding_id
end
