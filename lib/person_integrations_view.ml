module P = Server_person_integrations

type connect =
  | Login
  | Key

let all_connect = [ Login; Key ]

type refusal =
  | Native_unpublished
  | Native_tools_reach_other_homes
  | Native_tools_reach_person_homes
  | Person_homes_unread

let all_refusal =
  [ Native_unpublished
  ; Native_tools_reach_other_homes
  ; Native_tools_reach_person_homes
  ; Person_homes_unread
  ]
;;

type calls =
  | Allowed
  | Refused of refusal

type integration =
  { integration_id : string
  ; display_name : string
  ; connect : connect list
  ; models : string list
  ; calls : calls
  }

let refusal_of : Runtime_account_access.native_refusal -> refusal = function
  | Runtime_account_access.Native_unpublished -> Native_unpublished
  | Runtime_account_access.Native_tools_reach_other_homes (_ : Runtime_native_tools.posture) ->
    Native_tools_reach_other_homes
  | Runtime_account_access.Native_tools_reach_person_homes (_ : Runtime_native_tools.posture) ->
    Native_tools_reach_person_homes
  | Runtime_account_access.Person_homes_unread _ -> Person_homes_unread
;;

let integration_of (i : P.integration) : integration =
  { integration_id = i.P.integration_id
  ; display_name = i.P.display_name
  ; connect =
      (if i.P.takes_login then [ Login ] else [])
      @ if i.P.takes_key then [ Key ] else []
  ; models = i.P.models
  ; calls =
      (match i.P.calls with
       | P.Allowed -> Allowed
       | P.Refused refusal -> Refused (refusal_of refusal))
  }
;;

let load ~base_path =
  match Server_runtime_setup_actions.config ~base_path with
  | Error error -> Error (Server_runtime_setup_actions.error_message error)
  | Ok config -> Ok (List.map integration_of (P.of_config config))
;;
