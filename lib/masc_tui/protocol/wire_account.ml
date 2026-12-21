open Json_decode_fields
open Wire_common

let ( let* ) = Result.bind

let auth_provider_accounts_path = Provider_accounts_graphql_query.get_path
let auth_integrations_path = Person_integrations_graphql_query.get_path
let setup_accounts_verify_path = Runtime_verification_account.path
let setup_accounts_key_path = "/api/v1/setup/accounts/key"

let setup_accounts_key_entry_path ~provider_account_id =
  "/api/v1/setup/accounts/key/" ^ percent_encode (String.trim provider_account_id)

let require_object ~context = function
  | `Assoc _ as obj -> Ok obj
  | bad -> field_type_error context "an object" bad

(* ---- Provider Accounts & Runtimes ---- *)

type provider_key_state =
  | Key_readable
  | Key_missing
  | Key_unreadable
  | Key_not_looked_at

let provider_key_state_to_string = function
  | Key_readable -> "readable"
  | Key_missing -> "key_missing"
  | Key_unreadable -> "key_unreadable"
  | Key_not_looked_at -> "not_looked_at"

type provider_account_kind =
  | Provider_login
  | Provider_key of provider_key_state

(* What stopped the removal or the replacement of an account. The server sends
   one value, so an account is never stopped by both. *)
type provider_blocked =
  | Removal_start_given_up
  | Removal_key_not_removed
  | Removal_home_not_removed
  | Replacement_start_given_up

let provider_blocked_to_string = function
  | Removal_start_given_up -> "removal=start_given_up"
  | Removal_key_not_removed -> "removal=key_not_removed"
  | Removal_home_not_removed -> "removal=home_not_removed"
  | Replacement_start_given_up -> "replacement=start_given_up"

type provider_account = {
  provider_account_id : string;
  integration_id : string;
  kind : provider_account_kind;
  blocked : provider_blocked option;
}

type runtime_unread_reason =
  | Unread_configuration_unavailable
  | Unread_template_not_declared
  | Unread_model_not_bound
  | Unread_runtime_not_bound
  | Unread_not_materialized
  | Unread_key_missing
  | Unread_key_unreadable

let runtime_unread_reason_to_string = function
  | Unread_configuration_unavailable -> "configuration_unavailable"
  | Unread_template_not_declared -> "template_not_declared"
  | Unread_model_not_bound -> "model_not_bound"
  | Unread_runtime_not_bound -> "runtime_not_bound"
  | Unread_not_materialized -> "not_materialized"
  | Unread_key_missing -> "key_missing"
  | Unread_key_unreadable -> "key_unreadable"

type provider_runtime_model =
  | Runtime_model of string
  | Runtime_model_unread of runtime_unread_reason

type provider_runtime = {
  runtime_id : string;
  provider_account_id : string;
  model : provider_runtime_model;
}

type provider_accounts_snapshot = {
  provider_accounts : provider_account list;
  runtimes : provider_runtime list;
}

let provider_account_kind_of_graphql :
    Provider_accounts_graphql_t.account_kind -> provider_account_kind = function
  | Provider_accounts_graphql_t.Login -> Provider_login
  | Provider_accounts_graphql_t.Key_readable -> Provider_key Key_readable
  | Provider_accounts_graphql_t.Key_missing -> Provider_key Key_missing
  | Provider_accounts_graphql_t.Key_unreadable -> Provider_key Key_unreadable
  | Provider_accounts_graphql_t.Key_not_looked_at ->
      Provider_key Key_not_looked_at

let provider_blocked_of_graphql :
    Provider_accounts_graphql_t.blocked -> provider_blocked = function
  | Provider_accounts_graphql_t.Removal_start_given_up -> Removal_start_given_up
  | Provider_accounts_graphql_t.Removal_key_not_removed ->
      Removal_key_not_removed
  | Provider_accounts_graphql_t.Removal_home_not_removed ->
      Removal_home_not_removed
  | Provider_accounts_graphql_t.Replacement_start_given_up ->
      Replacement_start_given_up

let runtime_unread_reason_of_graphql :
    Provider_accounts_graphql_t.unread_reason -> runtime_unread_reason =
  function
  | Provider_accounts_graphql_t.Unread_configuration_unavailable ->
      Unread_configuration_unavailable
  | Provider_accounts_graphql_t.Unread_template_not_declared ->
      Unread_template_not_declared
  | Provider_accounts_graphql_t.Unread_model_not_bound -> Unread_model_not_bound
  | Provider_accounts_graphql_t.Unread_runtime_not_bound ->
      Unread_runtime_not_bound
  | Provider_accounts_graphql_t.Unread_not_materialized ->
      Unread_not_materialized
  | Provider_accounts_graphql_t.Unread_key_missing -> Unread_key_missing
  | Provider_accounts_graphql_t.Unread_key_unreadable -> Unread_key_unreadable

let provider_runtime_model_of_graphql :
    Provider_accounts_graphql_t.model -> provider_runtime_model = function
  | Provider_accounts_graphql_t.ProviderRuntimeModelKnown k ->
      Runtime_model k.model
  | Provider_accounts_graphql_t.ProviderRuntimeModelUnread u ->
      Runtime_model_unread (runtime_unread_reason_of_graphql u.reason)

let provider_account_of_graphql (a : Provider_accounts_graphql_t.account) :
    provider_account =
  {
    provider_account_id = a.provider_account_id;
    integration_id = a.integration_id;
    kind = provider_account_kind_of_graphql a.kind;
    blocked = Option.map provider_blocked_of_graphql a.blocked;
  }

let provider_runtime_of_graphql (r : Provider_accounts_graphql_t.runtime) :
    provider_runtime =
  {
    runtime_id = r.runtime_id;
    provider_account_id = r.provider_account_id;
    model = provider_runtime_model_of_graphql r.model;
  }

let decode_provider_accounts_snapshot json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Provider_accounts_graphql_t.query_root) =
    try
      Ok
        (Provider_accounts_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("provider accounts GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("provider accounts GraphQL JSON error: " ^ msg)
  in
  Ok
    {
      provider_accounts =
        List.map provider_account_of_graphql root.provider_accounts.accounts;
      runtimes =
        List.map provider_runtime_of_graphql root.provider_accounts.runtimes;
    }

(* ---- Person Integrations ([Query.personIntegrations]) ---- *)

type connect_method =
  | Connect_login
  | Connect_key

let equal_connect_method a b =
  match (a, b) with
  | Connect_login, Connect_login | Connect_key, Connect_key -> true
  | Connect_login, Connect_key | Connect_key, Connect_login -> false

let connect_method_to_string = function
  | Connect_login -> "login"
  | Connect_key -> "key"

type withheld_reason =
  | Withheld_model_undeclared
  | Withheld_runtime_declaration_invalid
  | Withheld_missing_credential
  | Withheld_invalid_credential
  | Withheld_unsupported_runtime
  | Withheld_tools_not_declared
  | Withheld_invalid_configuration
  | Withheld_client_not_authenticated
  | Withheld_client_not_started
  | Withheld_account_not_authorized

let withheld_reason_to_string = function
  | Withheld_model_undeclared -> "model_undeclared"
  | Withheld_runtime_declaration_invalid -> "runtime_declaration_invalid"
  | Withheld_missing_credential -> "missing_credential"
  | Withheld_invalid_credential -> "invalid_credential"
  | Withheld_unsupported_runtime -> "unsupported_runtime"
  | Withheld_tools_not_declared -> "tools_not_declared"
  | Withheld_invalid_configuration -> "invalid_configuration"
  | Withheld_client_not_authenticated -> "client_not_authenticated"
  | Withheld_client_not_started -> "client_not_started"
  | Withheld_account_not_authorized -> "account_not_authorized"

type withheld_model = {
  model : string;
  reason : withheld_reason;
}

type integration_refusal =
  | Refusal_native_unpublished
  | Refusal_native_tools_reach_other_homes
  | Refusal_native_tools_reach_person_homes
  | Refusal_person_homes_unread

let integration_refusal_to_string = function
  | Refusal_native_unpublished -> "native_unpublished"
  | Refusal_native_tools_reach_other_homes -> "native_tools_reach_other_homes"
  | Refusal_native_tools_reach_person_homes -> "native_tools_reach_person_homes"
  | Refusal_person_homes_unread -> "person_homes_unread"

type integration_calls =
  | Calls_allowed
  | Calls_refused of integration_refusal

type person_integration = {
  integration_id : string;
  display_name : string;
  connect : connect_method list;
  models : string list;
  withheld : withheld_model list;
  calls : integration_calls;
}

type person_integrations_snapshot = {
  integrations : person_integration list;
}

let connect_method_of_graphql :
    Person_integrations_graphql_t.connect_method -> connect_method = function
  | Person_integrations_graphql_t.Login -> Connect_login
  | Person_integrations_graphql_t.Key -> Connect_key

let withheld_reason_of_graphql :
    Person_integrations_graphql_t.withheld_reason -> withheld_reason = function
  | Person_integrations_graphql_t.Model_undeclared -> Withheld_model_undeclared
  | Person_integrations_graphql_t.Runtime_declaration_invalid ->
      Withheld_runtime_declaration_invalid
  | Person_integrations_graphql_t.Missing_credential ->
      Withheld_missing_credential
  | Person_integrations_graphql_t.Invalid_credential ->
      Withheld_invalid_credential
  | Person_integrations_graphql_t.Unsupported_runtime ->
      Withheld_unsupported_runtime
  | Person_integrations_graphql_t.Tools_not_declared ->
      Withheld_tools_not_declared
  | Person_integrations_graphql_t.Invalid_configuration ->
      Withheld_invalid_configuration
  | Person_integrations_graphql_t.Client_not_authenticated ->
      Withheld_client_not_authenticated
  | Person_integrations_graphql_t.Client_not_started ->
      Withheld_client_not_started
  | Person_integrations_graphql_t.Account_not_authorized ->
      Withheld_account_not_authorized

let integration_refusal_of_graphql :
    Person_integrations_graphql_t.refusal -> integration_refusal = function
  | Person_integrations_graphql_t.Native_unpublished ->
      Refusal_native_unpublished
  | Person_integrations_graphql_t.Native_tools_reach_other_homes ->
      Refusal_native_tools_reach_other_homes
  | Person_integrations_graphql_t.Native_tools_reach_person_homes ->
      Refusal_native_tools_reach_person_homes
  | Person_integrations_graphql_t.Person_homes_unread ->
      Refusal_person_homes_unread

(* [allowed] of the allowed member is a placeholder: GraphQL needs a field to
   select on an object type, and the member's name already says "allowed". *)
let integration_calls_of_graphql :
    Person_integrations_graphql_t.calls -> integration_calls = function
  | Person_integrations_graphql_t.PersonIntegrationCallsAllowed
      (_ : Person_integrations_graphql_t.calls_allowed) ->
      Calls_allowed
  | Person_integrations_graphql_t.PersonIntegrationCallsRefused r ->
      Calls_refused (integration_refusal_of_graphql r.refusal)

let person_integration_of_graphql
    (i : Person_integrations_graphql_t.integration) : person_integration =
  {
    integration_id = i.integration_id;
    display_name = i.display_name;
    connect = List.map connect_method_of_graphql i.connect;
    models = i.models;
    withheld =
      List.map
        (fun (w : Person_integrations_graphql_t.withheld_model) ->
          { model = w.model; reason = withheld_reason_of_graphql w.reason })
        i.withheld;
    calls = integration_calls_of_graphql i.calls;
  }

let person_integrations_graphql json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Person_integrations_graphql_t.query_root) =
    try
      Ok
        (Person_integrations_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("person integrations GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("person integrations GraphQL JSON error: " ^ msg)
  in
  Ok root.person_integrations

let decode_person_integrations_snapshot json =
  let* items = person_integrations_graphql json in
  Ok { integrations = List.map person_integration_of_graphql items }

(* ---- Verification ([POST /api/v1/setup/accounts/verify]) ---- *)

module Verification = Runtime_verification_account
type account_verify_response = Verification.t

let encode_account_verify ~provider_account_id ~model =
  `Assoc
    [
      ("provider_account_id", `String (String.trim provider_account_id));
      ("model", `String (String.trim model));
    ]

let decode_account_verify_response ~provider_account_id ~model =
  Verification.of_json ~provider_account_id:(String.trim provider_account_id)
    ~model:(String.trim model)

(* ---- Key Account Registration, Replacement & Removal ---- *)

type key_register_response = {
  provider_account_id : string;
  kind : string;
}

type key_replace_response = {
  provider_account_id : string;
  old_keys_removed : bool;
}

type key_remove_response = { provider_account_id : string }

let encode_key_register ~integration_id ~key =
  `Assoc
    [
      ("integration_id", `String (String.trim integration_id));
      ("key", `String key);
    ]

let encode_key_replace ~key = `Assoc [ ("key", `String key) ]
let encode_login_cancel () = `Assoc []

let decode_key_register_response json =
  let* obj = require_object ~context:setup_accounts_key_path json in
  let* provider_account_id =
    required_nonblank_string obj "provider_account_id"
  in
  let* kind = required_nonblank_string obj "kind" in
  let* () =
    if String.equal kind "key" then Ok ()
    else
      Error
        (Printf.sprintf "unexpected key register kind %S (expected \"key\")"
           kind)
  in
  Ok { provider_account_id; kind }

let checked_key_entry ~provider_account_id ~fields json =
  let* () = require_exact_object_fields "key account" ("provider_account_id" :: fields) json in
  let* id = required_nonblank_string json "provider_account_id" in
  if String.equal (String.trim provider_account_id) id then Ok id
  else Error "key account reply belongs to another account"

let decode_key_replace_response ~provider_account_id json =
  let* provider_account_id =
    checked_key_entry ~provider_account_id ~fields:["old_keys_removed"] json in
  let* old_keys_removed = required_bool_field json "old_keys_removed" in
  Ok { provider_account_id; old_keys_removed }

let decode_key_remove_response ~provider_account_id json =
  let* provider_account_id = checked_key_entry ~provider_account_id ~fields:[] json in
  Ok { provider_account_id }
