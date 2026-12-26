open Json_decode_fields
open Wire_common
open Result.Syntax

(* The catalog is the installed package list; it takes no directory (#56655). *)
let lane_addon_package_catalog_path () = "/api/v1/lane-addons/package-catalog"

let lane_addon_package_preview_path ~manifest_path =
  "/api/v1/lane-addons/package-preview?manifest_path="
  ^ percent_encode manifest_path

type registration = { run_id : string; arguments : string list }
type carried_package = { name : string; registration : registration option }

type addon_catalog_entry =
  | Catalog_issue of { path : string; message : string }
  | Catalog_package of {
      manifest_path : string;
      carried : carried_package option;
      id : string;
      title : string;
      revision : string;
      description : string option;
      ui_category : string option;
    }

(* Installed packages only: no folder rows, no parent to walk to (#56655). *)
type addon_package_catalog = {
  root : string;
  entries : addon_catalog_entry list;
}

type image_state = Available | Unverified of string
type execution = Host_process | Container of { image : string; state : image_state }

type addon_package_preview = {
  impact : Wire_addon_impact.t;
  manifest_path : string;
  id : string;
  revision : string;
  title : string;
  ui_category : string option;
  execution : execution;
  execution_revision : string;
  command : string list;
  directory : string option;
}

let decode_carried ~id json =
  let* fields = match json with
    | `Assoc fields -> Ok fields
    | bad -> field_type_error "package" "an object" bad
  in
  match List.assoc_opt "carried" fields, List.assoc_opt "registration" fields with
  | None, None -> Ok None
  | None, Some _ -> Error "Only a server package can suggest registration settings"
  | Some _, suggestion ->
      let* name = required_nonblank_string json "carried" in
      let* registration = match suggestion with
        | None -> Ok None
        | Some _ when not (String.equal name id) ->
            Error "Registration settings do not belong to this package"
        | Some value ->
            let* run_id = required_nonblank_string value "run_id" in
            let+ arguments = required_string_list value "arguments" in
            Some { run_id; arguments }
      in
      Ok (Some { name; registration })

let decode_addon_catalog_entry json =
  let* kind = required_nonblank_string json "kind" in
  match kind with
  | "issue" ->
      let* path = required_nonblank_string json "path" in
      let* message = required_string_field json "message" in
      Ok (Catalog_issue { path; message })
  | "package" ->
      let* manifest_path = required_nonblank_string json "manifest_path" in
      let* id = required_nonblank_string json "id" in
      let* title = required_nonblank_string json "title" in
      let* revision = required_nonblank_string json "revision" in
      let* carried = decode_carried ~id json in
      let* description = optional_nonblank_string json "description" in
      let* ui_category = optional_nonblank_string json "ui_category" in
      Ok
        (Catalog_package
           { manifest_path; carried; id; title; revision; description; ui_category })
  | other -> Error (Printf.sprintf "unknown package catalog entry kind %S" other)

let decode_addon_package_catalog json =
  let* _, body = unwrap_v2_or_raw json in
  let* root =
    match optional_nonblank_string body "root" with
    | Ok (Some r) -> Ok r
    | Ok None -> Ok ""
    | Error _ as err -> err
  in
  let* items = required_list_field body "entries" in
  let* entries = decode_list "entries" decode_addon_catalog_entry items in
  Ok { root; entries }

let decode_addon_package_preview json =
  let* _, body = unwrap_v2_or_raw json in
  let* manifest_path = required_nonblank_string body "manifest_path" in
  let* impact = required_object_field body "impact" in
  let* impact = Wire_addon_impact.decode impact in
  let* pkg = required_object_field body "package" in
  let* id = required_nonblank_string pkg "id" in
  let* revision = required_nonblank_string pkg "revision" in
  let* title = required_nonblank_string pkg "title" in
  let* ui_category = optional_nonblank_string pkg "ui_category" in
  let* command = optional_string_list pkg "command" in
  let* directory = optional_nonblank_string pkg "directory" in
  let* execution_revision = required_nonblank_string body "execution_revision" in
  let* () =
    if is_lowercase_sha256_hex execution_revision then Ok ()
    else Error "Invalid Add-on execution revision"
  in
  let* ex = required_object_field body "execution" in
  let* kind = required_nonblank_string ex "kind" in
  let* execution = match kind with
    | "host_process" -> Ok Host_process
    | "container" ->
        let* image = required_nonblank_string ex "image_name" in
        let* inspection = required_object_field ex "image" in
        let* status = required_nonblank_string inspection "state" in
        let+ state = match status with
          | "available" -> Ok Available
          | "unverified" ->
              let+ detail = required_nonblank_string inspection "detail" in
              Unverified detail
          | other -> Error (Printf.sprintf "Unknown Add-on image state %S" other)
        in
        Container { image; state }
    | _ -> Error "Unknown Add-on execution kind"
  in
  Ok
    {
      impact;
      manifest_path;
      id;
      revision;
      title;
      ui_category;
      execution;
      execution_revision;
      command;
      directory;
    }
