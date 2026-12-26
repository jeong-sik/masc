open Json_decode_fields
open Wire_common
open Result.Syntax

(* The catalog is the installed package list; it takes no directory (#56655). *)
let lane_addon_package_catalog_path () = "/api/v1/lane-addons/package-catalog"

let lane_addon_package_preview_path ~manifest_path =
  "/api/v1/lane-addons/package-preview?manifest_path="
  ^ percent_encode manifest_path

type addon_catalog_entry =
  | Catalog_issue of { path : string; message : string }
  | Catalog_package of {
      manifest_path : string;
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

type addon_package_preview = {
  impact : Wire_addon_impact.t;
  manifest_path : string;
  id : string;
  revision : string;
  title : string;
  ui_category : string option;
  execution_kind : string;
  image_name : string option;
  image_state : string option;
  exported_tools : string list;
  contributions : string list;
  command : string list;
  directory : string option;
}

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
      let* revision =
        match optional_nonblank_string json "revision" with
        | Ok (Some r) -> Ok r
        | Ok None -> Ok "0"
        | Error _ as err -> err
      in
      let* description = optional_nonblank_string json "description" in
      let* ui_category = optional_nonblank_string json "ui_category" in
      Ok
        (Catalog_package
           { manifest_path; id; title; revision; description; ui_category })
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
  let* revision =
    match optional_nonblank_string pkg "revision" with
    | Ok (Some r) -> Ok r
    | Ok None -> Ok "0"
    | Error _ as err -> err
  in
  let* title = required_nonblank_string pkg "title" in
  let* ui_category = optional_nonblank_string pkg "ui_category" in
  let* command = optional_string_list pkg "command" in
  let* directory = optional_nonblank_string pkg "directory" in
  let* contrib_items = optional_list_field pkg "contributions" in
  let contributions =
    List.filter_map
      (function
        | `String s -> Some s
        | `Assoc _ as obj -> (
            match optional_nonblank_string obj "kind" with
            | Ok (Some k) -> Some k
            | Ok None | Error _ -> None)
        | _ -> None)
      contrib_items
  in
  let* tool_items = optional_list_field pkg "exported_tools" in
  let exported_tools =
    List.filter_map
      (function
        | `String s -> Some s
        | `Assoc _ as obj -> (
            match optional_nonblank_string obj "name" with
            | Ok (Some n) -> Some n
            | Ok None | Error _ -> None)
        | _ -> None)
      tool_items
  in
  let* exec_opt = optional_object_field body "execution" in
  let execution_kind, image_name, image_state =
    match exec_opt with
    | None -> ("host_process", None, None)
    | Some ex ->
        let kind =
          match optional_nonblank_string ex "kind" with
          | Ok (Some k) -> k
          | Ok None | Error _ -> "host_process"
        in
        let img_name =
          match optional_nonblank_string ex "image_name" with
          | Ok v -> v
          | Error _ -> None
        in
        let img_state =
          match optional_object_field ex "image" with
          | Ok (Some img) -> (
              match optional_nonblank_string img "state" with
              | Ok v -> v
              | Error _ -> None)
          | Ok None | Error _ -> None
        in
        (kind, img_name, img_state)
  in
  Ok
    {
      impact;
      manifest_path;
      id;
      revision;
      title;
      ui_category;
      execution_kind;
      image_name;
      image_state;
      exported_tools;
      contributions;
      command;
      directory;
    }
