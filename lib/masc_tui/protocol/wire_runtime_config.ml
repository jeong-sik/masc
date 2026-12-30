open Json_decode_fields
open Wire_common
open Result.Syntax

let runtime_config_raw_path = "/api/v1/runtime/config/raw"
let runtime_config_raw_read_path = Runtime_config_raw_graphql_query.get_path

type runtime_edit_source = {
  path : string;
  revision : Runtime_commit_wire.config_source_revision;
  text : string;
}

let source_for_revision ~path ~text ~hex =
  let revision = Runtime_commit_wire.config_source_revision_of_text text in
  if String.equal (String.trim path) "" || String.contains path '\000' then
    Error "Expected a runtime configuration path"
  else if String.equal (Runtime_commit_wire.config_source_revision_to_string revision) hex
  then Ok { path; text; revision }
  else Error "Runtime configuration revision does not identify the source"

let encode_runtime_edit source ~text =
  `Assoc
    [ "source_text", `String text
    ; "expected_source_path", `String source.path
    ; "expected_source_revision", `String (Runtime_commit_wire.config_source_revision_to_string source.revision)
    ]

type runtime_edit_commit = Durable | Durable_with_warnings | Durability_unconfirmed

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
  source_for_revision ~path:raw.path ~text:raw.source_text ~hex:raw.source_revision

let decode_runtime_edit_commit ~path ~text json =
  let* _, body = unwrap_v2_or_raw json in
  let* () = require_write_ok body in
  let* () = require_string_value body "state" "committed" in
  let* () = require_string_value body "path" path in
  let* saved = required_string_field body "source_text" in
  if not (String.equal text saved) then Error "Runtime commit changed the submitted text"
  else
    let* hex = required_string_field body "source_revision" in
    let* source = source_for_revision ~path ~text ~hex in
    let* receipt = Runtime_commit_wire.Commit.of_yojson (member "commit" body) in
    if not (Runtime_commit_wire.equal_config_source_revision receipt.source_revision source.revision)
    then Error "Runtime commit does not match the source"
    else
      match receipt.durability, receipt.lock_warnings with
      | Runtime_commit_wire.Durable, [] -> Ok Durable
      | Runtime_commit_wire.Durable, _ :: _ -> Ok Durable_with_warnings
      | Runtime_commit_wire.Durability_unconfirmed _, _ -> Ok Durability_unconfirmed
