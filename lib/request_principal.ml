type t =
  { caller : Auth_gate.authenticated
  ; agent_name : string
  ; role : Masc_domain.agent_role
  }

let of_caller (caller : Auth_gate.authenticated) =
  { caller
  ; agent_name = Auth_gate.actor_of_principal caller.principal
  ; role = Auth_gate.tool_role caller
  }
;;

let credential_id t =
  match t.caller.binding with
  | Auth_gate.Session id -> Authz_types.Session_id.to_string id
  | Auth_gate.Pat id -> Authz_types.Pat_id.to_string id
  | Auth_gate.Service_credential id -> Authz_types.Service_credential_id.to_string id
  | Auth_gate.Player_credential id -> Authz_types.Player_credential_id.to_string id
;;
