(** What a person may connect, as typed values: the answer of
    [GET /api/v1/auth/integrations] without its JSON. [Query.personIntegrations]
    reads it. The codes of the REST answer are these constructors in lower
    case ([connect], [refusal] and [reason]), so the two answers say the same
    words. *)

(** How a person connects an integration. *)
type connect =
  | Login
  | Key

val all_connect : connect list

(** Why a model of a provider is not called here: a refusal of
    {!Runtime_account_access.native_refusal}, one constructor each. *)
type refusal =
  | Native_unpublished
  | Native_tools_reach_other_homes
  | Native_tools_reach_person_homes
  | Person_homes_unread

val all_refusal : refusal list

(** Why a binding of a provider names no model a person may call:
    {!Server_person_integrations.withheld}, with the refusal of a verification
    of the row ({!Runtime_verification.unavailable}) as a constructor of its
    own and without the diagnostic that some of them carry. *)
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

val all_reason : reason list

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
  ; connect : connect list  (** Login first, then key, as the REST answer lists them. *)
  ; models : string list
  ; withheld : withheld_model list
  ; calls : calls
  }

(** The integrations of the runtime.toml of [base_path], in declared order. The
    error is the sentence of {!Server_runtime_setup_actions.error_message}. *)
val load : base_path:string -> (integration list, string) result
