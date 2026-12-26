type registration =
  | Upsert
  | Create_only of Workspace.config
  | Create_under_manifest_lock of Workspace.config

type refusal =
  | Server_starting
  | No_caller
  | Person_keeper
  | Not_admin_session
  | Invalid_name of string
  | Already_exists
  | Not_recorded of string

let check_creation_snapshot config name =
  match Keeper_access.operator_edits_definition ~keeper:name with
  | Error Persons_keeper -> Error Person_keeper
  | Error Authorization_unread ->
    Error (Not_recorded "Could not verify the Keeper's owner.")
  | Ok () ->
    (match Keeper_turn_up.snapshot_occupies_name config name with
     | Ok false -> Ok ()
     | Ok true -> Error Already_exists
     | Error detail -> Error (Not_recorded detail))
;;

(* An operator record alone makes a dormant declaration eligible for boot.
   Keep the check and that write under the same lock as the config editor.
   Release it before keeper_up takes its own locks and rechecks at commit. *)
let with_name ~registration name register =
  let without_snapshot config = Result.bind (check_creation_snapshot config name) register in
  match registration with
  | Upsert -> register ()
  | Create_under_manifest_lock config -> without_snapshot config
  | Create_only config ->
    let module Config = Keeper_turn_up_config_persistence in
    (match Config.with_current_config_revision ~config ~keeper_name:name (fun revision ->
       match revision.manifest with
       | Sha256 _ -> Error Already_exists
       | Missing -> without_snapshot config)
     with
     | Error detail ->
       Log.Dashboard.warn "cannot check Keeper %s configuration: %s" name detail;
       Error (Not_recorded "Could not check for an existing Keeper configuration.")
     | Ok { value; warnings } ->
       List.iter
         (fun warning ->
           Log.Dashboard.warn "Keeper %s registration: %s" name
             (Yojson.Safe.to_string (Config.warning_to_yojson warning)))
         warnings;
       value)
;;

let ensure_registered ~registration caller engine_name =
  match Runtime_account_access.current_multi_account_zone (), caller with
  | None, (Some _ | None) -> Error Server_starting
  | Some _, None -> Error No_caller
  | Some (zone, _), Some { Server_auth_context.caller; state } ->
    (match Authz_keeper_state.engine_owner state.Authz_state.keepers engine_name with
     | Some Authz_keeper_state.Operator -> with_name ~registration engine_name (fun () -> Ok ())
     | Some (Authz_keeper_state.Person _) -> Error Person_keeper
     | None ->
       if not (Server_auth_context.is_admin_session caller)
       then Error Not_admin_session
       else (
         match Authz_types.Engine_name.of_string engine_name with
         | Error err -> Error (Invalid_name (Authz_id.error_to_string err))
         | Ok name ->
           with_name ~registration engine_name (fun () ->
             Authz_keeper.register_operator
               zone
               ~author:(Authz_records.Author.Authenticated caller.Auth_gate.principal)
               name
             |> Result.map_error (fun err -> Not_recorded (Authz_keeper.error_detail err)))))
;;
