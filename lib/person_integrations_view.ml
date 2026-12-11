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

type reason =
  | Model_undeclared
  | Runtime_declaration_invalid
  | Missing_credential
  | Invalid_credential
  | Unsupported_runtime
  | Tools_not_declared
  | Invalid_configuration
  | Client_not_authenticated
  | Client_not_started
  | Account_not_authorized

let all_reason =
  [ Model_undeclared
  ; Runtime_declaration_invalid
  ; Missing_credential
  ; Invalid_credential
  ; Unsupported_runtime
  ; Tools_not_declared
  ; Invalid_configuration
  ; Client_not_authenticated
  ; Client_not_started
  ; Account_not_authorized
  ]
;;

type calls =
  | Allowed
  | Refused of refusal

type withheld_model =
  { model : string
  ; reason : reason
  }

type integration =
  { integration_id : string
  ; display_name : string
  ; connect : connect list
  ; models : string list
  ; withheld : withheld_model list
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

let reason_of : P.withheld -> reason = function
  | P.Model_undeclared -> Model_undeclared
  | P.Runtime_declaration_invalid -> Runtime_declaration_invalid
  | P.Model_refused unavailable ->
    (match unavailable with
     | Runtime_verification.Missing_credential (_ : string) -> Missing_credential
     | Runtime_verification.Invalid_credential (_ : string) -> Invalid_credential
     | Runtime_verification.Unsupported_runtime -> Unsupported_runtime
     | Runtime_verification.Tools_not_declared -> Tools_not_declared
     | Runtime_verification.Invalid_configuration (_ : string) -> Invalid_configuration
     | Runtime_verification.Client_not_authenticated (_ : string) -> Client_not_authenticated
     | Runtime_verification.Client_not_started (_ : string) -> Client_not_started
     | Runtime_verification.Account_not_authorized (_ : string) -> Account_not_authorized)
;;

let integration_of (i : P.integration) : integration =
  { integration_id = i.P.integration_id
  ; display_name = i.P.display_name
  ; connect =
      (if i.P.takes_login then [ Login ] else [])
      @ if i.P.takes_key then [ Key ] else []
  ; models = i.P.models
  ; withheld =
      List.map (fun (model, why) -> { model; reason = reason_of why }) i.P.withheld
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
