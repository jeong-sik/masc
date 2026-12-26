(** MASC authorization: the caller the gate admitted and the permission
    checks the dispatcher runs for it. *)

open Masc_domain

include Auth_credential_base

type permission_narrowing =
  | Unnarrowed
  | Narrowed_by of
      { permission_set_id : Authz_types.Permission_set_id.t
      ; name : string
      ; permissions : Authz_permission_set_event.Permissions.t
      }

type permission_check =
  | Permission_allowed
  | Permission_outside_role
  | Permission_outside_set of { name : string }

let narrowing_of_principal (state : Authz_state.t) = function
  | Authz_types.Principal.Service (_ : Authz_types.Service_id.t) -> Unnarrowed
  | Authz_types.Principal.Human user_id ->
    if
      Authz_principal_state.has_admin_assignment state.Authz_state.principals user_id
      || Authz_principal_state.has_player_assignment state.Authz_state.principals user_id
    then Unnarrowed
    else (
      match Authz_permission_set_state.held_by state.Authz_state.permission_sets user_id with
      | None -> Unnarrowed
      | Some permission_set_id ->
        let nothing = Authz_permission_set_event.Permissions.of_list [] in
        (match
           Authz_permission_set_state.find state.Authz_state.permission_sets permission_set_id
         with
         | Some { Authz_permission_set_state.definition; created_at_ms = _; revised_at_ms = _ } ->
           (* The log does not have a revision that was given up, and that one may
              have allowed less than this definition does (design 8.3). *)
           let given_up =
             Authz_state.is_held state (Authz_records.Subject.Permission_set permission_set_id)
           in
           Narrowed_by
             { permission_set_id
             ; name = Authz_permission_set_event.Name.to_string definition.name
             ; permissions = (if given_up then nothing else definition.permissions)
             }
         | None ->
           (* Invariant guarantees a held set exists; fail closed if absent. *)
           Narrowed_by
             { permission_set_id
             ; name = Authz_types.Permission_set_id.to_string permission_set_id
             ; permissions = nothing
             }))
;;

let check_permission ~role ~narrowing ~permission =
  if not (has_permission role permission)
  then Permission_outside_role
  else (
    match narrowing with
    | Unnarrowed -> Permission_allowed
    | Narrowed_by { name; permissions; permission_set_id = _ } ->
      if Authz_permission_set_event.Permissions.mem permission permissions
      then Permission_allowed
      else Permission_outside_set { name })
;;

let authorize_permission_for_role
    ~agent_name
    ~role
    ~narrowing
    ~permission
  : (unit, masc_error) result
  =
  match check_permission ~role ~narrowing ~permission with
  | Permission_allowed -> Ok ()
  | Permission_outside_role ->
    Error
      (Auth
         (Auth_error.Forbidden
            { agent = agent_name; action = permission_to_string permission }))
  | Permission_outside_set { name } ->
    Error
      (Auth
         (Auth_error.Forbidden
            { agent = agent_name
            ; action =
                Printf.sprintf
                  "%s (permission set %s lacks %s)"
                  (permission_to_string permission)
                  name
                  (permission_to_string permission)
            }))
;;

let pat_effect_of_permission : permission -> Authz_types.Effect.t option = function
  | CanReadState -> Some Authz_types.Effect.Read_state
  | CanAddTask
  | CanClaimTask
  | CanCompleteTask
  | CanBroadcast
  | CanVote
  | CanPlayMachine -> Some Authz_types.Effect.Use_tool
  | CanInit
  | CanReset
  | CanAdmin -> None
;;

(* No scope carries the permission, so a wider PAT does not help. The person
   may hold it by their role all the same, and then it works without the PAT:
   the refusal says so. *)
let no_pat_carries ~action permission =
  Printf.sprintf
    "%s (a PAT does not get %s; a signed-in browser session of an Admin does)"
    action
    (permission_to_string permission)
;;

let authorize_permission_for_pat_binding ~agent_name ~pat_binding ~permission
  : (unit, masc_error) result
  =
  match pat_binding with
  | Authz_types.Pat_binding.Not_pat -> Ok ()
  | Authz_types.Pat_binding.Pat { Authz_types.Pat_scope.scope; expires_at = _ } ->
    (match pat_effect_of_permission permission with
     | None ->
       Error
         (Auth
            (Auth_error.Forbidden
               { agent = agent_name
               ; action = no_pat_carries ~action:(permission_to_string permission) permission
               }))
     | Some effect_ ->
       if
         Authz_types.Effect_scope.mem
           effect_
           scope.Authz_types.Authorization_scope.allowed_effects
       then Ok ()
       else
         Error
           (Auth
              (Auth_error.Forbidden
                 { agent = agent_name
                 ; action =
                     Printf.sprintf
                       "%s (PAT scope lacks %s)"
                       (permission_to_string permission)
                       (Authz_types.Effect.to_string effect_)
                 })))
;;

let unknown_tool_class tool_name =
  if String.trim tool_name = "" then "empty" else "external"
;;

let record_unknown_tool_denial ~agent_name ~tool_name =
  Otel_metric_store_core.inc_counter
    Otel_identity_metric_names.metric_auth_unknown_tool_denials
    ~labels:[ "agent_name", agent_name; "tool_class", unknown_tool_class tool_name ]
    ()
;;

type tool_access =
  | Tool_in_role of permission
  | Tool_outside_role of permission
  | Tool_outside_permission_set of
      { permission : permission
      ; permission_set_name : string
      }
  | Tool_unregistered

let tool_access ~role ~narrowing ~tool_name =
  match Tool_catalog.registered_metadata tool_name with
  | None -> Tool_unregistered
  | Some metadata ->
    (match check_permission ~role ~narrowing ~permission:metadata.required_permission with
     | Permission_allowed -> Tool_in_role metadata.required_permission
     | Permission_outside_role -> Tool_outside_role metadata.required_permission
     | Permission_outside_set { name } ->
       Tool_outside_permission_set
         { permission = metadata.required_permission; permission_set_name = name })
;;

let authorize_tool_for_principal
    ~agent_name
    ~role
    ~pat_binding
    ~narrowing
    ~tool_name
  : (unit, masc_error) result
  =
  match tool_access ~role ~narrowing ~tool_name with
  | Tool_in_role permission ->
    authorize_permission_for_pat_binding ~agent_name ~pat_binding ~permission
  | Tool_outside_role permission ->
    (* An Admin who comes with a PAT is judged with the role of a Member, so
       an Admin tool is refused here and not for the scope of the PAT. *)
    let action =
      match pat_binding, pat_effect_of_permission permission with
      | Authz_types.Pat_binding.Pat (_ : Authz_types.Pat_scope.t), None ->
        no_pat_carries ~action:tool_name permission
      | Authz_types.Pat_binding.Pat (_ : Authz_types.Pat_scope.t), Some (_ : Authz_types.Effect.t)
      | Authz_types.Pat_binding.Not_pat, (Some (_ : Authz_types.Effect.t) | None) -> tool_name
    in
    Error (Auth (Auth_error.Forbidden { agent = agent_name; action }))
  | Tool_outside_permission_set { permission; permission_set_name } ->
    Error
      (Auth
         (Auth_error.Forbidden
            { agent = agent_name
            ; action =
                Printf.sprintf
                  "%s (permission set %s lacks %s)"
                  tool_name
                  permission_set_name
                  (permission_to_string permission)
            }))
  | Tool_unregistered ->
    let () = record_unknown_tool_denial ~agent_name ~tool_name in
    Error
      (Auth
         (Auth_error.Forbidden
            { agent = agent_name; action = "use unregistered tool: " ^ tool_name }))
;;
