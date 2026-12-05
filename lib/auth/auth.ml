(** MASC authorization: the caller the gate admitted and the permission
    checks the dispatcher runs for it. *)

open Masc_domain

include Auth_credential_base

let authorize_permission_for_role ~agent_name ~role ~permission
  : (unit, masc_error) result
  =
  if has_permission role permission
  then Ok ()
  else
    Error
      (Auth
         (Auth_error.Forbidden
            { agent = agent_name; action = permission_to_string permission }))
;;

(* Who a request is: the caller [Auth_gate] admitted, as the MCP transport
   and the dispatcher read it (RFC-a-request-reads-its-bearer-once-at-the-door).
   The type is private, so a value always stands for an admission the gate
   made. [credential] is the agent credential the gate's verdict names.
   [token] stays empty: the gate does not hand the raw bearer on. *)
type request_principal =
  { agent_name : string
  ; role : agent_role
  ; pat_binding : Authz_types.Pat_binding.t
  ; credential : agent_credential
  ; token : string
  }

let request_principal_of_auth_gate
    ~agent_name
    ~role
    ~pat_binding
    ~binding_id =
  let credential =
    { id = None
    ; agent_id = None
    ; agent_name
    ; token = binding_id
    ; role
    ; created_at = ""
    ; expires_at = None
    }
  in
  { agent_name; role; pat_binding; credential; token = "" }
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
               { agent = agent_name; action = permission_to_string permission }))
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
  Auth_metric_store.inc_counter
    Auth_metric_store.metric_auth_unknown_tool_denials
    ~labels:[ "agent_name", agent_name; "tool_class", unknown_tool_class tool_name ]
    ()
;;

type tool_access =
  | Tool_in_role of permission
  | Tool_outside_role of permission
  | Tool_unregistered

let tool_access ~role ~tool_name =
  match Tool_catalog.registered_metadata tool_name with
  | None -> Tool_unregistered
  | Some metadata ->
    if has_permission role metadata.required_permission
    then Tool_in_role metadata.required_permission
    else Tool_outside_role metadata.required_permission
;;

let authorize_tool_for_principal ~agent_name ~role ~pat_binding ~tool_name
  : (unit, masc_error) result
  =
  match tool_access ~role ~tool_name with
  | Tool_in_role permission ->
    authorize_permission_for_pat_binding ~agent_name ~pat_binding ~permission
  | Tool_outside_role (_ : permission) ->
    Error (Auth (Auth_error.Forbidden { agent = agent_name; action = tool_name }))
  | Tool_unregistered ->
    let () = record_unknown_tool_denial ~agent_name ~tool_name in
    Error
      (Auth
         (Auth_error.Forbidden
            { agent = agent_name; action = "use unregistered tool: " ^ tool_name }))
;;
