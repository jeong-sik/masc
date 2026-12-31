open Json_decode_fields
open Wire_common
open Result.Syntax

type target = {
  installation_id : string;
  source_revision : string;
  desired_revision : string;
}

type log_target =
  | Registered of target
  | Manual of string
  | Owned of { owner : string; instance_id : string }

type kind =
  | Input | Output | Action | Tool | Screen | Page | Endpoint | External
  | Patch_in | Patch_out | Patch | Consumer | Storage | Capability

type change = Provided | Dependent | Retained

type item = { kind : kind; name : string; detail : string option; change : change }
type t = { complete : bool; items : item list }
type logs = { unreadable_rows : int; entries : Wire_infra.system_log_entry list }
type log_origin = Worker_stderr of int option | Action_receipt | Other

let log_instance_id (row : Wire_infra.system_log_entry) =
  match member "instance_id" row.details with
  | `String id when String.trim id <> "" -> Some id
  | `String _ | `Null | `Assoc _ | `List _ | `Bool _ | `Int _ | `Intlit _ | `Float _ -> None

let log_origin (row : Wire_infra.system_log_entry) =
  if not (String.equal row.module_name "LaneAddon") then Other
  else if member "stream" row.details = `String "stderr" then
    let dropped = match required_int_field row.details "dropped_bytes" with
      | Ok n when n >= 0 -> Some n
      | Ok _ | Error _ -> None in
    Worker_stderr dropped
  else if member "event" row.details = `String "action" then Action_receipt
  else Other

let target (d : Wire_lane_addons.addon_declaration) =
  { installation_id = d.id; source_revision = d.source_revision;
    desired_revision = d.desired_revision }

let equal_target a b =
  String.equal a.installation_id b.installation_id
  && String.equal a.source_revision b.source_revision
  && String.equal a.desired_revision b.desired_revision

let path row =
  "/api/v1/lane-addons/impact?installation_id=" ^ percent_encode row.installation_id

let log_id = function
  | Registered target -> target.installation_id
  | Manual id -> id
  | Owned { owner; _ } -> owner

let logs_path target =
  Dashboard_logs_graphql_query.get_path ~limit:(Some 200)
    ~installation:(Some (log_id target))

let kind_of_string = function
  | "input" -> Some Input
  | "output" -> Some Output
  | "action" -> Some Action
  | "tool" -> Some Tool
  | "screen" -> Some Screen
  | "page" -> Some Page
  | "endpoint" -> Some Endpoint
  | "external" -> Some External
  | "patch_in" -> Some Patch_in
  | "patch_out" -> Some Patch_out
  | "patch" -> Some Patch
  | "consumer" -> Some Consumer
  | "storage" -> Some Storage
  | "capability" -> Some Capability
  | _ -> None

let effect_of_string = function
  | "provided" -> Some Provided
  | "dependent" -> Some Dependent
  | "retained" -> Some Retained
  | _ -> None

let decode_item json =
  let* kind = decode_enum ~field:"kind" kind_of_string json in
  let* change = decode_enum ~field:"effect" effect_of_string json in
  let* name = required_nonblank_string json "name" in
  let* detail = optional_string_field json "detail" in
  Ok { kind; name; detail; change }

let decode json =
  let* complete = required_bool_field json "complete" in
  let* items = required_list_field json "items" in
  let* items = decode_list "items" decode_item items in
  Ok { complete; items }

let decode_installation expected json =
  let* _, body = unwrap_v2_or_raw json in
  let* installation_id = required_nonblank_string body "installation_id" in
  let* source_revision = required_nonblank_string body "source_revision" in
  let* desired_revision = required_nonblank_string body "desired_revision" in
  if equal_target expected { installation_id; source_revision; desired_revision }
  then decode body
  else Error "Add-on installation or revision changed"

let decode_graphql_log_entry (row : Dashboard_logs_graphql_t.dashboard_log_entry)
    =
  let* ts = required_text ~what:"dashboardLogs entry ts" row.ts in
  let* source = required_text ~what:"dashboardLogs entry source" row.source in
  let* module_name =
    required_text ~what:"dashboardLogs entry module" row.module_name
  in
  let* details = parse_response_json row.details_json in
  let level =
    match row.level with
    | Dashboard_logs_graphql_t.Level_debug -> Wire_infra.Log_debug
    | Level_info -> Wire_infra.Log_info
    | Level_warn -> Wire_infra.Log_warn
    | Level_error -> Wire_infra.Log_error
  in
  Ok
    {
      Wire_infra.seq = row.seq;
      ts;
      level;
      source;
      module_name;
      message = row.message;
      keeper = nonblank_opt_str (Some row.keeper_name);
      turn_id = row.turn_id;
      category = None;
      details;
    }

let decode_logs target json =
  let expected = log_id target in
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Dashboard_logs_graphql_t.query_root) =
    try
      Ok
        (Dashboard_logs_graphql_j.query_root_of_string
           (Yojson.Safe.to_string normalized))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("dashboardLogs GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("dashboardLogs GraphQL JSON error: " ^ msg)
  in
  let logs = root.dashboard_logs in
  let* unreadable_rows =
    match logs.query.unreadable_rows with
    | Some n when n >= 0 -> Ok n
    | Some _ -> Error "field \"unreadableRows\" must not be negative"
    | None -> Error "field \"unreadableRows\" is required for installation logs"
  in
  let* entries = decode_list "entries" decode_graphql_log_entry logs.entries in
  let belongs (entry : Wire_infra.system_log_entry) =
    member "installation_id" entry.details = `String expected
  in
  let source_ok =
    match logs.source with
    | Dashboard_logs_graphql_t.Source_system_log_daily_files -> true
    | Source_masc_log_ring -> false
  in
  if source_ok
     && Option.equal String.equal logs.query.installation (Some expected)
     && List.for_all belongs entries
  then Ok { unreadable_rows; entries }
  else Error "The log response is not for the selected installation"
