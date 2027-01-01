open Json_decode_fields
open Wire_common

open Result.Syntax

let auth_provider_accounts_path = Provider_accounts_graphql_query.get_path
let auth_integrations_path = Person_integrations_graphql_query.get_path
let setup_accounts_verify_path = Runtime_verification_account.path
let setup_accounts_key_path = "/api/v1/setup/accounts/key"

let setup_accounts_key_entry_path ~provider_account_id =
  "/api/v1/setup/accounts/key/" ^ percent_encode (String.trim provider_account_id)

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
  | Unread_not_materialized

type provider_runtime = {
  runtime_id : string;
  provider_account_id : string;
  model : string;
  effort : string option;
  thinking : bool option;
  unread : runtime_unread_reason option;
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
  | Provider_accounts_graphql_t.Unread_not_materialized ->
      Unread_not_materialized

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
    model = r.model;
    effort = r.effort;
    thinking = r.thinking;
    unread = Option.map runtime_unread_reason_of_graphql r.unread;
  }

module Account_ids = Set.Make (String)

(* A row is the target of a verification, key change or removal. Never
   silently normalize a target or choose between rows for the same ID. *)
let provider_accounts rows =
  let rec read seen acc = function
    | [] -> Ok (List.rev acc)
    | (row : Provider_accounts_graphql_t.account) :: rest ->
        let* id = authz_id ~field:"providerAccountId" row.provider_account_id in
        if Account_ids.mem id seen then Error "duplicate provider account"
        else if String.equal row.integration_id ""
                || not (String.equal (String.trim row.integration_id) row.integration_id)
        then Error "invalid provider account integration"
        else read (Account_ids.add id seen) (provider_account_of_graphql row :: acc) rest
  in
  read Account_ids.empty [] rows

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
  let* accounts = provider_accounts root.provider_accounts.accounts in
  Ok
    {
      provider_accounts = accounts;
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

type person_model = {
  model : string;
  efforts : string list option;
  thinking_switch : bool;
}

type person_integration = {
  integration_id : string;
  display_name : string;
  connect : connect_method list;
  models : person_model list;
  calls : integration_calls;
}

type person_integrations_snapshot = {
  integrations : person_integration list;
}

let connect_method_of_graphql :
    Person_integrations_graphql_t.connect_method -> connect_method = function
  | Person_integrations_graphql_t.Login -> Connect_login
  | Person_integrations_graphql_t.Key -> Connect_key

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

let person_model_of_graphql (m : Person_integrations_graphql_t.person_model) :
    person_model =
  { model = m.model; efforts = m.efforts; thinking_switch = m.thinking_switch }

let person_integration_of_graphql
    (i : Person_integrations_graphql_t.integration) : person_integration =
  {
    integration_id = i.integration_id;
    display_name = i.display_name;
    connect = List.map connect_method_of_graphql i.connect;
    models = List.map person_model_of_graphql i.models;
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

let decode_account_verify_response = Verification.of_json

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

let key_receipt ~status ~fields json =
  if not (Int.equal status 200) then Error "unexpected key account status"
  else
    let* _ =
      object_fields ~context:"key account" ~required:("provider_account_id" :: fields) json
      |> Result.map_error (fun _ -> "unexpected key account receipt")
    in
    let* id = required_string_field json "provider_account_id" in
    authz_id ~field:"provider_account_id" id

let decode_key_register_response ~status json =
  let* provider_account_id = key_receipt ~status ~fields:["kind"] json in
  let* kind = required_string_field json "kind" in
  if String.equal kind "key" then Ok { provider_account_id; kind }
  else Error "unexpected key registration kind"

let checked_key_entry ~provider_account_id ~status ~fields json =
  let* id = key_receipt ~status ~fields json in
  if String.equal provider_account_id id then Ok id
  else Error "key account reply belongs to another account"

let decode_key_replace_response ~provider_account_id ~status json =
  let* provider_account_id =
    checked_key_entry ~provider_account_id ~status ~fields:["old_keys_removed"] json in
  let* old_keys_removed = required_bool_field json "old_keys_removed" in
  Ok { provider_account_id; old_keys_removed }

let decode_key_remove_response ~provider_account_id ~status json =
  let* provider_account_id = checked_key_entry ~provider_account_id ~status ~fields:[] json in
  Ok { provider_account_id }
