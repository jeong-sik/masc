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
  Wire_infra.system_logs_path () ^ "&installation=" ^ percent_encode (log_id target)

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

let decode_logs target json =
  let expected = log_id target in
  let* _, body = unwrap_v2_or_raw json in
  let* source = required_nonblank_string body "source" in
  let* query = required_object_field body "query" in
  let* installation = required_nonblank_string query "installation" in
  let* unreadable_rows = required_nonnegative_int_field query "unreadable_rows" in
  let* entries = Wire_infra.decode_system_log_snapshot body in
  let belongs (entry : Wire_infra.system_log_entry) =
    member "installation_id" entry.details = `String expected
  in
  if String.equal source "system_log_daily_files"
     && String.equal installation expected
     && List.for_all belongs entries then Ok { unreadable_rows; entries }
  else Error "The log response is not for the selected installation"
