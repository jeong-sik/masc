open Result.Syntax

type visibility = Shared | Operator_only | Keeper_only of string

let visibility_to_json = function
  | Shared -> `Assoc ["kind", `String "shared"]
  | Operator_only -> `Assoc ["kind", `String "operator"]
  | Keeper_only keeper -> `Assoc ["kind", `String "keeper"; "keeper", `String keeper]
let visibility_of_fields fields =
  let* () = if List.length (List.filter (fun (key, _) -> String.equal key "visibility") fields) = 1
    then Ok () else Error "missing or duplicate retained read visibility" in
  let* value = match List.assoc_opt "visibility" fields with
    | Some value -> Lane_addon_json.object_ value | None -> Error "missing retained read visibility" in
  match List.sort (fun (a, _) (b, _) -> String.compare a b) value with
  | ["kind", `String "shared"] -> Ok Shared
  | ["kind", `String "operator"] -> Ok Operator_only
  | ["keeper", `String keeper; "kind", `String "keeper"] when String.trim keeper <> "" -> Ok (Keeper_only keeper)
  | _ -> Error "invalid retained read visibility"
let can_read access = function
  | Shared -> true
  | Operator_only -> (match access with Lane_addon_sources.Operator_configuration -> true
      | Keeper _ | Unauthenticated -> false)
  | Keeper_only owner -> (match access with
      | Lane_addon_sources.Operator_configuration -> true
      | Keeper keeper -> String.equal owner keeper | Unauthenticated -> false)
let require_read access visibility =
  if can_read access visibility then Ok () else Error "Lane instance is unavailable to this caller"
let resolve_effective_keeper_caller ~access = function
  | Some c -> c
  | None ->
    (match Runtime_account_access.keeper_access_environment () with
     | Runtime_account_access.Test_operator_access ->
       (match access with
        | Lane_addon_sources.Operator_configuration | Lane_addon_sources.Keeper _ ->
          Keeper_access.Operator_keeper_turn
        | Lane_addon_sources.Unauthenticated -> Keeper_access.Unresolved_turn)
     | Runtime_account_access.Multi_account_zone _
     | Runtime_account_access.No_keeper_access -> Keeper_access.Unresolved_turn)
let judge_keeper_visibility ~caller ~scope ~keeper =
  match Keeper_id.Keeper_name.of_string keeper with
  | Error _ -> Error (Lane_addon_operation.Policy_rejected "caller is not authorized for this Keeper")
  | Ok keeper_name ->
    (match
       Keeper_access.judge_named_keeper
         ~caller
         ~scope
         ~allow_unregistered_for_admin:false
         ~keeper:(Keeper_id.Keeper_name.to_string keeper_name)
     with
     | Keeper_access.Allowed -> Ok ()
     | Keeper_access.Denied_access ->
         Error (Lane_addon_operation.Policy_rejected "caller is not authorized for this Keeper")
     | Keeper_access.Denied_pat_lacks_own_keeper ->
       Error
         (Lane_addon_operation.Policy_rejected
            (Auth_gate.reason_to_string Auth_gate.Pat_scope_lacks_own_keeper)))
let judge_operator_only_visibility ~access ~caller ~scope =
  match caller with
  (* An operator-owned Keeper retains its own Lane identity. Apply the
     Inspect/Slice boundary on replay and to downstream installations
     that inherit operator visibility. *)
  | Keeper_access.Operator_keeper_turn when can_read access Operator_only -> Ok ()
  | Keeper_access.Operator_keeper_turn
  | Keeper_access.Person_keeper_turn (_ : Authz_types.Engine_name.t)
  | Keeper_access.Unresolved_turn
  | Keeper_access.Slack_linked_person (_ : Authz_types.User_id.t) ->
    Error (Lane_addon_operation.Policy_rejected "caller is not authorized for this Keeper")
  | Keeper_access.Caller authenticated ->
    let operates =
      Keeper_access.is_admin_session authenticated
      ||
      (match authenticated.Auth_gate.role, authenticated.Auth_gate.pat_binding with
       | ( Masc_domain.Admin
         , Authz_types.Pat_binding.Pat { Authz_types.Pat_scope.scope = pat_scope; expires_at = _ } ) ->
         Authz_types.Effect_scope.names
           Authz_types.Effect.Manage_operator_keeper
           pat_scope.Authz_types.Authorization_scope.allowed_effects
       | Masc_domain.Admin, Authz_types.Pat_binding.Not_pat
       | ( (Masc_domain.Worker | Masc_domain.Player)
         , (Authz_types.Pat_binding.Not_pat | Authz_types.Pat_binding.Pat (_ : Authz_types.Pat_scope.t)) ) ->
         false)
    in
    if not operates
    then Error (Lane_addon_operation.Policy_rejected "caller is not authorized for this Keeper")
    else (
      match scope with
      | Keeper_access_scope.Private_read -> Ok ()
      | Keeper_access_scope.Private_mutate
      | Keeper_access_scope.Sandbox_or_stop
      | Keeper_access_scope.Operator_admin ->
        if Keeper_access.pat_allows_keeper_mutation authenticated
        then Ok ()
        else
          Error
            (Lane_addon_operation.Policy_rejected
               (Auth_gate.reason_to_string Auth_gate.Pat_scope_lacks_own_keeper)))
let require_visibility_for_caller ~access ~keeper_caller ~scope visibility =
  match Runtime_account_access.keeper_access_environment () with
  | Runtime_account_access.Test_operator_access ->
      Lane_addon_operation.request_result (require_read access visibility)
  | Runtime_account_access.No_keeper_access ->
    Error (Lane_addon_operation.Policy_rejected "caller is not authorized for this Keeper")
  | Runtime_account_access.Multi_account_zone _ ->
    (match visibility with
     | Shared -> Ok ()
     | Operator_only -> judge_operator_only_visibility ~access ~caller:keeper_caller ~scope
     | Keeper_only keeper -> judge_keeper_visibility ~caller:keeper_caller ~scope ~keeper)
let visibility_covers consumer producer = match consumer, producer with
  | Operator_only, _ | _, Shared -> true
  | Keeper_only a, Keeper_only b -> String.equal a b
  | Shared, (Operator_only | Keeper_only _) | Keeper_only _, Operator_only -> false
let storage_input_allowed ~shared_storage = function
  | Keeper_only _ -> not shared_storage
  | Operator_only | Shared -> true
let storage_input_error = "shared storage conflicts with a Keeper-owned binding"
