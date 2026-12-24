module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

(* ------------------------------------------------------------------------- *)
(* Person integrations (Query.personIntegrations)                            *)
(*                                                                           *)
(* What the Keeper editor and the Integrations tab read: each integration a  *)
(* person may connect, the models to offer for it and whether the runtime    *)
(* calls it. The caller must manage providers of their own.                  *)
(* ------------------------------------------------------------------------- *)

let person_connect_name = function
  | Person_integrations_view.Login -> "LOGIN"
  | Person_integrations_view.Key -> "KEY"

let person_connect_typ =
  Schema.enum "PersonConnectMethod"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (person_connect_name v) ~value:v)
         Person_integrations_view.all_connect)

let person_refusal_name = function
  | Person_integrations_view.Native_unpublished -> "NATIVE_UNPUBLISHED"
  | Person_integrations_view.Native_tools_reach_other_homes ->
      "NATIVE_TOOLS_REACH_OTHER_HOMES"
  | Person_integrations_view.Native_tools_reach_person_homes ->
      "NATIVE_TOOLS_REACH_PERSON_HOMES"
  | Person_integrations_view.Person_homes_unread -> "PERSON_HOMES_UNREAD"

let person_refusal_typ =
  Schema.enum "PersonIntegrationRefusal"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (person_refusal_name v) ~value:v)
         Person_integrations_view.all_refusal)

let person_calls_typ : (Graphql_request_context.ctx, [ `PersonIntegrationCalls ]) Schema.abstract_typ =
  Schema.union "PersonIntegrationCalls"

let person_calls_as_allowed =
  Schema.add_type person_calls_typ
    (Schema.obj "PersonIntegrationCallsAllowed"
       ~fields:
         [ Schema.field "allowed"
             ~typ:(Schema.non_null Schema.bool)
             ~args:Arg.[]
             ~resolve:(fun _ () -> true)
         ])

let person_calls_as_refused =
  Schema.add_type person_calls_typ
    (Schema.obj "PersonIntegrationCallsRefused"
       ~fields:
         [ Schema.field "refusal"
             ~typ:(Schema.non_null person_refusal_typ)
             ~args:Arg.[]
             ~resolve:(fun _ (refusal : Person_integrations_view.refusal) ->
               refusal)
         ])

let person_model_typ =
  Schema.obj "PersonModel"
    ~fields:
      [ Schema.field "model"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Person_integrations_view.model) ->
            m.Person_integrations_view.model)
      ; Schema.field "efforts"
          ~typ:(Schema.list (Schema.non_null Schema.string))
          ~args:Arg.[]
          ~resolve:(fun _ (m : Person_integrations_view.model) ->
            Option.map
              (List.map Llm_provider.Reasoning_effort.to_string)
              m.Person_integrations_view.efforts)
      ; Schema.field "thinkingSwitch"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Person_integrations_view.model) ->
            m.Person_integrations_view.thinking_switch)
      ]

let person_integration_typ =
  Schema.obj "PersonIntegration"
    ~fields:
      [ Schema.field "integrationId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (i : Person_integrations_view.integration) ->
            i.Person_integrations_view.integration_id)
      ; Schema.field "displayName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (i : Person_integrations_view.integration) ->
            i.Person_integrations_view.display_name)
      ; Schema.field "connect"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null person_connect_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (i : Person_integrations_view.integration) ->
            i.Person_integrations_view.connect)
      ; Schema.field "models"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null person_model_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (i : Person_integrations_view.integration) ->
            i.Person_integrations_view.models)
      ; Schema.field "calls"
          ~typ:(Schema.non_null person_calls_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (i : Person_integrations_view.integration) ->
            match i.Person_integrations_view.calls with
            | Person_integrations_view.Allowed -> person_calls_as_allowed ()
            | Person_integrations_view.Refused refusal ->
                person_calls_as_refused refusal)
      ]

let personal_keeper_readers_name = function
  | Authz_keeper_event.Owner_only -> "OWNER_ONLY"
  | Authz_keeper_event.Shared_pool -> "SHARED_POOL"

let personal_keeper_readers_typ =
  Schema.enum "PersonalKeeperReaders"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (personal_keeper_readers_name v) ~value:v)
         [ Authz_keeper_event.Owner_only; Authz_keeper_event.Shared_pool ])

let personal_keeper_typ =
  Schema.obj "PersonalKeeper"
    ~fields:
      [ Schema.field "keeperId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Personal_keepers_view.keeper) ->
            k.Personal_keepers_view.keeper_id)
      ; Schema.field "engineName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Personal_keepers_view.keeper) ->
            k.Personal_keepers_view.engine_name)
      ; Schema.field "runtimeId" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (k : Personal_keepers_view.keeper) ->
            k.Personal_keepers_view.runtime_id)
      ; Schema.field "readers"
          ~typ:(Schema.non_null personal_keeper_readers_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Personal_keepers_view.keeper) ->
            k.Personal_keepers_view.readers)
      ]

(* Whose login each runtime runs on: the lists that name a Keeper's runtime
   put the email of the account beside it. *)
type setup_integration = {
  setup_integration_id : string;
  setup_runtime_ids : string list;
}

let setup_integration_typ =
  Schema.obj "SetupIntegration"
    ~fields:
      [ Schema.field "id"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : setup_integration) -> r.setup_integration_id)
      ; Schema.field "configuredRuntimeIds"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (r : setup_integration) -> r.setup_runtime_ids)
      ]

let setup_account_read_typ =
  Schema.obj "SetupAccountRead"
    ~fields:
      [ Schema.field "email"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Runtime_account_email.account) ->
            Runtime_account_email.to_string a.email)
      ; Schema.field "plan"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (a : Runtime_account_email.account) -> a.plan)
      ]

let setup_account_unread_cause_name = function
  | Runtime_account_email.Source_unavailable -> "SOURCE_UNAVAILABLE"
  | Runtime_account_email.Source_unrecognized -> "SOURCE_UNRECOGNIZED"
  | Runtime_account_email.Not_reported -> "NOT_REPORTED"
  | Runtime_account_email.Invalid_email -> "INVALID_EMAIL"
  | Runtime_account_email.Environment_credential -> "ENVIRONMENT_CREDENTIAL"

let setup_account_unread_cause_typ =
  Schema.enum "SetupAccountUnreadCause"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (setup_account_unread_cause_name v) ~value:v)
         Runtime_account_email.all_of_missing)

let setup_account_not_read_typ =
  Schema.obj "SetupAccountNotRead"
    ~fields:
      [ Schema.field "cause"
          ~typ:(Schema.non_null setup_account_unread_cause_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Runtime_account_email.missing) -> m)
      ]

let setup_account_state_typ :
    (Graphql_request_context.ctx, [ `SetupAccountState ]) Schema.abstract_typ =
  Schema.union "SetupAccountState"

let setup_account_as_read =
  Schema.add_type setup_account_state_typ setup_account_read_typ

let setup_account_as_not_read =
  Schema.add_type setup_account_state_typ setup_account_not_read_typ

let setup_account_email_typ =
  Schema.obj "SetupAccountEmail"
    ~fields:
      [ Schema.field "integrationId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:
            (fun _ (o : Runtime_account_email.account Runtime_account_email.observation) ->
            o.integration_id)
      ; Schema.field "account"
          ~typ:(Schema.non_null setup_account_state_typ)
          ~args:Arg.[]
          ~resolve:
            (fun _ (o : Runtime_account_email.account Runtime_account_email.observation) ->
            match o.email with
            | Ok account -> setup_account_as_read account
            | Error missing -> setup_account_as_not_read missing)
      ]

type setup_inventory_view = {
  setup_integrations : setup_integration list;
  setup_account_emails :
    Runtime_account_email.account Runtime_account_email.observation list;
}

let setup_inventory_typ =
  Schema.obj "SetupInventory"
    ~fields:
      [ Schema.field "integrations"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null setup_integration_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (v : setup_inventory_view) -> v.setup_integrations)
      ; Schema.field "accountEmails"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null setup_account_email_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (v : setup_inventory_view) -> v.setup_account_emails)
      ]

let setup_inventory_of_config (config : Runtime_schema.config) =
  let runtime_ids (provider : Runtime_schema.provider) =
    List.filter_map
      (fun (binding : Runtime_schema.binding) ->
        if String.equal binding.provider_id provider.id
        then Some (Runtime_schema.binding_key binding)
        else None)
      config.bindings
  in
  { setup_integrations =
      List.map
        (fun (provider : Runtime_schema.provider) ->
          { setup_integration_id = provider.id
          ; setup_runtime_ids = runtime_ids provider
          })
        config.providers
  ; setup_account_emails =
      Runtime_account_email.observe_providers
        ~read:Runtime_account_email.read_account
        config.providers
  }
