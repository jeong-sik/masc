open Result.Syntax
module C = Lane_webhook_config

type error = Permission_denied | Declaration_changed | Connection_denied | Invalid_key of string | Storage_unavailable
let error_to_string = function
  | Permission_denied -> "only this Keeper's private owner may provision its webhook connection"
  | Declaration_changed -> "webhook declaration changed; read its current source revision"
  | Connection_denied -> "webhook connection does not belong to this Keeper"
  | Invalid_key detail -> detail
  | Storage_unavailable -> "webhook credential approval could not be retained"
type grant_status =
  | Grant_ready
  | Grant_missing
  | Grant_needs_reapproval
  | Grant_invalid_key
  | Grant_identity_unavailable
  | Grant_storage_unavailable
let digest json = Agent_core_sha256.(to_hex (digest_string (Yojson.Safe.to_string (Yojson.Safe.sort json))))
let operator_json keeper = `Assoc ["kind",`String "operator_keeper";"keeper",`String keeper]
let person_json keeper owner keeper_id =
  `Assoc ["kind",`String "person_keeper";"keeper",`String keeper;
          "owner",`String (Authz_types.User_id.to_string owner);
          "keeper_id",`String (Authz_types.Keeper_id.to_string keeper_id)]
let principal_json keeper = match Runtime_account_access.engine_keeper_admission keeper with
  | Registered_operator_keeper -> Ok (operator_json keeper)
  | Active_person_keeper {owner;keeper_id;runtime_assigned=_} -> Ok (person_json keeper owner keeper_id)
  | Owner_disabled _ | Unregistered_keeper | Authz_uncertain -> Error "webhook Keeper principal unavailable"
let keeper_subject keeper = Result.map digest (principal_json keeper)

let subject_in ~state keeper =
  match Authz_keeper_state.engine_owner state.Authz_state.keepers keeper with
  | None -> None
  | Some Operator -> Some (digest (operator_json keeper))
  | Some (Person (owner, id)) -> Some (digest (person_json keeper owner id))

let keeper_recipient_at_selection keeper =
  match Runtime_account_access.keeper_access_environment () with
  | No_keeper_access -> `Uncertain
  | Test_operator_access | Multi_account_zone _ ->
      (match Runtime_account_access.engine_keeper_admission keeper with
       | Registered_operator_keeper -> `Principal (digest (operator_json keeper))
       | Active_person_keeper {owner; keeper_id; runtime_assigned=_}
       | Owner_disabled {owner; keeper_id} -> `Principal (digest (person_json keeper owner keeper_id))
       | Unregistered_keeper -> `Unregistered
       | Authz_uncertain -> `Uncertain)
let authorized_subject ~caller ~keeper =
  match Runtime_account_access.keeper_access_environment () with
  | No_keeper_access -> Error Permission_denied
  | Test_operator_access ->
      if Keeper_access.check_in_process ~caller ~scope:Private_mutate ~keeper
      then Ok (digest (operator_json keeper)) else Error Permission_denied
  | Multi_account_zone zone ->
      (match Authz_zone.read zone with
       | Error _ -> Error Permission_denied
       | Ok trusted ->
           let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
           if not (Keeper_access.check ~state ~caller ~scope:Private_mutate ~keeper)
           then Error Permission_denied else
           subject_in ~state keeper |> Option.to_result ~none:Permission_denied)
(* Standard Webhooks 1.0 symmetric keys: 192–512 bits. *)
let decode_key protocol key = match protocol with
  | C.Masc_v1 -> if key="" then Error "empty webhook key" else Ok key
  | Standard_v1 ->
      (match String.split_on_char '_' (Keeper_secret_projection.strip_one_final_newline key) with
       | ["whsec";encoded] ->
           (match Base64.decode encoded with
            | Ok bytes when String.length bytes >= 24 && String.length bytes <= 64
                && String.equal encoded (Base64.encode_string bytes) -> Ok bytes
            | Ok _ | Error _ -> Error "invalid Standard Webhooks symmetric key")
       | _ -> Error "invalid Standard Webhooks key serialization")
  | Github_v1 | Stripe_v1 | Slack_v1 | Discord_v1 | Linear_v1 | Vercel_v1 | Cloudevents_hmac_v1 | Hmac_sha256_v1 ->
      let stripped = Keeper_secret_projection.strip_one_final_newline key in
      if stripped="" then Error "empty webhook key" else Ok stripped
  | Bearer_v1 | Cloudevents_v1 ->
      let stripped = Keeper_secret_projection.strip_one_final_newline key in
      if stripped="" then Error "empty webhook key"
      else if not (String.for_all (fun c -> c >= '!' && c <= '~') stripped) then
        Error (C.protocol_to_string protocol ^ " token must contain visible ASCII characters without whitespace or control characters")
      else Ok stripped
let approval_revision (d:Lane_addon_config.declaration) connection =
  digest (`Assoc ["installation_id",`String d.id;"run_id",`String d.run_id;
      "configuration_revision",`String d.revision;"connection",C.to_json connection])
let secrets_root ~base_path =
  Filename.concat (Common.masc_dir_from_base_path ~base_path) Keeper_secret_projection.secrets_dirname
let root ~base_path = Filename.concat (secrets_root ~base_path) "webhook-keepers"
let path ~base_path ~subject (d:Lane_addon_config.declaration) (connection:C.t) =
  let installation = Agent_core_sha256.(to_hex (digest_string d.id)) in
  Filename.concat (root ~base_path) (Filename.concat subject (Filename.concat installation (connection.id ^ ".json")))
let exact_key ~subject ~declaration ~connection body =
  try match Yojson.Safe.from_string body with
    | `Assoc fields when List.sort String.compare (List.map fst fields) = ["approval_revision";"key";"principal";"version"] ->
        (match List.assoc "version" fields,List.assoc "principal" fields,List.assoc "approval_revision" fields,List.assoc "key" fields with
         | `Int 1,`String owner,`String revision,`String key
           when String.equal owner subject && String.equal revision (approval_revision declaration connection) ->
             let+ _ = decode_key connection.C.protocol key in key
         | _ -> Error "webhook approval does not match its current owner and connection")
    | _ -> Error "invalid webhook approval record"
  with Yojson.Json_error _ -> Error "invalid webhook approval record"
let inspect_record ~subject ~declaration ~connection body =
  try match Yojson.Safe.from_string body with
    | `Assoc fields when List.sort String.compare (List.map fst fields) = ["approval_revision";"key";"principal";"version"] ->
        (match List.assoc "version" fields,List.assoc "principal" fields,List.assoc "approval_revision" fields,List.assoc "key" fields with
         | `Int 1,`String owner,`String revision,`String key when String.equal owner subject ->
             if not (String.equal revision (approval_revision declaration connection)) then Grant_needs_reapproval
             else (match decode_key connection.C.protocol key with Ok _ -> Grant_ready | Error _ -> Grant_invalid_key)
         | _ -> Grant_needs_reapproval)
    | _ -> Grant_invalid_key
  with Yojson.Json_error _ -> Grant_invalid_key
let inspect ~base_path ~declaration ~connection =
  match connection.C.identity with
  | Installation -> Grant_storage_unavailable
  | Keeper name ->
      (match keeper_subject name with
       | Error _ -> Grant_identity_unavailable
       | Ok subject ->
           let file = path ~base_path ~subject declaration connection in
           match Fs_compat.load_owned_regular_file_with_snapshot ~owner_uid:(Unix.geteuid ()) ~single_link:true
               ~ownership_root:(secrets_root ~base_path) file with
           | Error _ -> Grant_storage_unavailable
           | Ok None -> Grant_missing
           | Ok (Some row) -> inspect_record ~subject ~declaration ~connection row.content)
let read ~base_path ~subject ~declaration ~connection =
  let* keeper = match connection.C.identity with Keeper name -> Ok name | Installation -> Error "not a personal webhook" in
  let* current = keeper_subject keeper in
  let* () = if String.equal subject current then Ok () else Error "webhook principal changed" in
  let file = path ~base_path ~subject declaration connection in
  let* observed = Fs_compat.load_owned_regular_file_with_snapshot ~owner_uid:(Unix.geteuid ()) ~single_link:true
      ~ownership_root:(secrets_root ~base_path) file
      |> Result.map_error (fun _ -> "webhook approval unavailable") in
  match observed with
  | None -> Error "webhook owner has not provisioned this connection"
  | Some row -> exact_key ~subject ~declaration ~connection row.content
let authorize_declaration ~base_path (d:Lane_addon_config.declaration) =
  List.fold_left (fun prior (connection:C.t) -> let* () = prior in match connection.identity with
    | Installation -> Ok () | Keeper name ->
        let* subject = keeper_subject name in
        Result.map (fun _ -> ()) (read ~base_path ~subject ~declaration:d ~connection)) (Ok ()) d.webhooks
let ensure_directory_with ~strict_permissions ~create_mode path =
  Systhread_host.run ~label:"lane-webhook-ensure-directory" (fun () ->
    let inspect () =
      let stat = Unix.lstat path in
      if stat.Unix.st_kind = Unix.S_DIR
         && ((not strict_permissions)
             || (stat.st_uid = Unix.geteuid () && stat.st_perm land 0o022 = 0))
      then Ok ()
      else Error Storage_unavailable
    in
    try inspect () with
    | Unix.Unix_error (Unix.ENOENT, _, _) ->
        (try Unix.mkdir path create_mode; inspect () with
         | Unix.Unix_error (Unix.EEXIST, _, _) ->
             (try inspect () with Unix.Unix_error _ | Sys_error _ -> Error Storage_unavailable)
         | Unix.Unix_error _ | Sys_error _ -> Error Storage_unavailable)
    | Unix.Unix_error _ | Sys_error _ -> Error Storage_unavailable)
let ensure_parent_directory path =
  ensure_directory_with ~strict_permissions:false ~create_mode:0o755 path
let ensure_directory path =
  ensure_directory_with ~strict_permissions:true ~create_mode:0o700 path
let provision ~config ~caller ~keeper ~declaration:(d:Lane_addon_config.declaration) ~binding_id ~expected_source_revision ~key =
  let* subject = authorized_subject ~caller ~keeper in
  let* () = if String.equal expected_source_revision d.source_revision then Ok () else Error Declaration_changed in
  let* () = match d.authority with Operator_marked when d.enabled -> Ok () | Operator_marked | Unmarked -> Error Connection_denied in
  let* connection = match List.find_opt (fun (c:C.t) -> String.equal c.id binding_id) d.webhooks with
    | Some ({identity=Keeper owner;_} as c) when String.equal keeper owner -> Ok c
    | Some {identity = Keeper _ | Installation; _} | None -> Error Connection_denied in
  let* _ = decode_key connection.protocol key |> Result.map_error (fun detail -> Invalid_key detail) in
  let base_path = config.Workspace.base_path in
  let file = path ~base_path ~subject d connection in
  let masc = Common.masc_dir_from_base_path ~base_path in
  let ownership_root = secrets_root ~base_path in
  let directory = Filename.dirname file in
  let* () = ensure_parent_directory masc in
  let directories = [ownership_root; root ~base_path; Filename.dirname directory; directory] in
  let* () = List.fold_left (fun prior dir -> let* () = prior in ensure_directory dir) (Ok ()) directories in
  let* _ = Fs_compat.load_owned_regular_file_with_snapshot ~owner_uid:(Unix.geteuid ()) ~single_link:true ~ownership_root file
      |> Result.map_error (fun _ -> Storage_unavailable) in
  let body = Yojson.Safe.to_string (`Assoc ["version",`Int 1;"principal",`String subject;
      "approval_revision",`String (approval_revision d connection);"key",`String key]) in
  let* () = Fs_compat.write_file_atomic_strict_staged file ~write:(fun oc ->
      Unix.fchmod (Unix.descr_of_out_channel oc) 0o600;
      output_string oc body)
      |> Result.map_error (fun _ -> Storage_unavailable) in
  let* row = Fs_compat.load_owned_regular_file_with_snapshot ~owner_uid:(Unix.geteuid ()) ~single_link:true ~ownership_root file
      |> Result.map_error (fun _ -> Storage_unavailable) in
  match row with
  | Some row when String.equal row.content body -> Ok ()
  | Some _ | None -> Error Storage_unavailable
