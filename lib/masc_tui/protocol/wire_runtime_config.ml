open Json_decode_fields
open Wire_common
open Result.Syntax

let runtime_config_raw_path = "/api/v1/runtime/config/raw"
let runtime_config_raw_read_path = Runtime_config_raw_graphql_query.get_path

type runtime_edit_source = {
  path : string;
  revision : string;
  text : string;
}

let decode_runtime_edit_source json =
  let* _, body = unwrap_v2_or_raw json in
  let* ok = required_bool_field body "ok" in
  let* path = required_nonblank_string body "path" in
  let* revision = required_nonblank_string body "source_revision" in
  match ok, member "source_text" body with
  | true, `String text -> Ok { path; revision; text }
  | _ -> Error "Expected the current runtime.toml source"

let encode_runtime_edit source ~text =
  `Assoc
    [ "source_text", `String text
    ; "expected_source_path", `String source.path
    ; "expected_source_revision", `String source.revision
    ]

type runtime_edit_commit = Durable | Durability_unconfirmed

let decode_runtime_config_raw_source json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Runtime_config_raw_graphql_t.query_root) =
    try
      Ok
        (Runtime_config_raw_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("runtimeConfigRaw GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("runtimeConfigRaw GraphQL JSON error: " ^ msg)
  in
  let raw = root.Runtime_config_raw_graphql_t.runtime_config_raw in
  let path = String.trim raw.path in
  let revision = String.trim raw.source_revision in
  if String.equal path "" then Error "runtimeConfigRaw.path must not be blank"
  else if String.equal revision "" then
    Error "runtimeConfigRaw.sourceRevision must not be blank"
  else Ok { path; revision; text = raw.source_text }

let decode_runtime_edit_commit ~path json =
  let* source = decode_runtime_edit_source json in
  let* _, body = unwrap_v2_or_raw json in
  let* commit = match member "commit" body with
    | `Assoc _ as commit -> Ok commit
    | _ -> Error "Expected a runtime configuration commit receipt"
  in
  let* revision = required_nonblank_string commit "source_revision" in
  if not (String.equal path source.path && String.equal revision source.revision)
  then Error "Runtime commit does not match the source"
  else
    match member "state" body, member "durability" commit with
    | `String "committed", `String "durable" -> Ok Durable
    | `String "committed", `String "unconfirmed" -> Ok Durability_unconfirmed
    | _ -> Error "Expected a runtime configuration commit receipt"
