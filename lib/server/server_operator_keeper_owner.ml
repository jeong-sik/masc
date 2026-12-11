type refusal =
  | Server_starting
  | No_caller
  | Person_keeper
  | Not_admin_session
  | Invalid_name of string
  | Not_recorded of string

let ensure_registered caller engine_name =
  match Runtime_account_access.current_multi_account_zone (), caller with
  | None, (Some _ | None) -> Error Server_starting
  | Some _, None -> Error No_caller
  | Some (zone, _), Some { Server_auth_context.caller; state } ->
    (match Authz_keeper_state.engine_owner state.Authz_state.keepers engine_name with
     | Some Authz_keeper_state.Operator -> Ok ()
     | Some (Authz_keeper_state.Person _) -> Error Person_keeper
     | None ->
       if not (Server_auth_context.is_admin_session caller)
       then Error Not_admin_session
       else (
         match Authz_types.Engine_name.of_string engine_name with
         | Error err -> Error (Invalid_name (Authz_id.error_to_string err))
         | Ok name ->
           (match
              Authz_keeper.register_operator
                zone
                ~author:(Authz_records.Author.Authenticated caller.Auth_gate.principal)
                name
            with
            | Ok () -> Ok ()
            | Error err -> Error (Not_recorded (Authz_keeper.error_detail err)))))
;;
