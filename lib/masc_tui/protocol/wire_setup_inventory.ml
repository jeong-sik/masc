open Json_decode_fields
open Wire_common
open Result.Syntax

let setup_inventory_read_path = Setup_inventory_graphql_query.get_path
let setup_credential_path = "/api/v1/setup/credential"

type setup_integration = { id : string; configured_runtime_ids : string list }
type setup_account_email = { integration_id : string; email : string option }

type setup_inventory = {
  integrations : setup_integration list;
  account_emails : setup_account_email list;
}

let require_nonblank_setup_field field s =
  let trimmed = String.trim s in
  if String.equal trimmed "" then
    Error (Printf.sprintf "setup inventory %s must not be blank" field)
  else Ok trimmed

let decode_setup_integration (row : Setup_inventory_graphql_t.setup_integration) =
  let* id = require_nonblank_setup_field "id" row.id in
  Ok { id; configured_runtime_ids = row.configured_runtime_ids }

let decode_setup_account_email
    (row : Setup_inventory_graphql_t.setup_account_email) =
  let* integration_id =
    require_nonblank_setup_field "integrationId" row.integration_id
  in
  let* email =
    match row.account with
    | Setup_inventory_graphql_t.SetupAccountRead read ->
        Result.map Option.some (require_nonblank_setup_field "email" read.email)
    | Setup_inventory_graphql_t.SetupAccountNotRead _ -> Ok None
  in
  Ok { integration_id; email }

let decode_setup_inventory json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Setup_inventory_graphql_t.query_root) =
    try
      Ok
        (Setup_inventory_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("setupInventory GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("setupInventory GraphQL JSON error: " ^ msg)
  in
  let inventory = root.Setup_inventory_graphql_t.setup_inventory in
  let* integrations =
    decode_list "integrations" decode_setup_integration
      inventory.Setup_inventory_graphql_t.integrations
  in
  let* account_emails =
    decode_list "accountEmails" decode_setup_account_email
      inventory.Setup_inventory_graphql_t.account_emails
  in
  Ok { integrations; account_emails }

let encode_setup_credential ~provider_id ~secret ~source_revision =
  `Assoc
    [ ("provider_id", `String provider_id);
      ("secret", `String secret);
      ("source_revision", `String source_revision) ]
