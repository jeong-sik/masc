type metadata = {
  id : string;
  title : string; revision : string; description : string option;
  ui_category : Lane_addon_category.t option;
  carried : Lane_addon_carried.id option;
}

let metadata_of_package (package : Lane_addon_types.package) =
  { id = package.id; title = package.title; revision = package.revision;
    description = package.presentation.description; ui_category = package.ui_category;
    carried = Lane_addon_carried.same_package package }

type image_state =
  | Image_available
  | Image_unverified of string

type entry =
  | Package of { manifest_path : string; metadata : metadata; image : image_state option }
  | Issue of { path : string; message : string }
type t = { root : string; entries : entry list }
open Result.Syntax

let io f =
  try Ok (f ()) with
  | Unix.Unix_error (error, operation, _) -> Error (operation ^ ": " ^ Unix.error_message error)
  | Sys_error detail -> Error detail

let within ~base path =
  path = base || base = Filename.dir_sep
  || String.starts_with ~prefix:(base ^ Filename.dir_sep) path

(* A workspace that has not installed anything yet has no packages folder. That
   is an empty catalog, not an error a member should have to report. *)
let realpath_if_present path =
  try Ok (Some (Unix.realpath path)) with
  | Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
  | Unix.Unix_error (error, operation, _) -> Error (operation ^ ": " ^ Unix.error_message error)
  | Sys_error detail -> Error detail

let discover ~base_path ~root ~load_package =
  let* base = io (fun () -> Unix.realpath base_path) in
  let root_error = "Package folder must be a readable folder inside the workspace" in
  let* resolved_root = match realpath_if_present root with
    | Error _ -> Error root_error
    | Ok None -> Ok None
    | Ok (Some resolved) ->
        if not (within ~base resolved) then Error root_error else Ok (Some resolved) in
  match resolved_root with
  | None -> Ok { root; entries = [] }
  | Some root ->
    let* names = io (fun () -> Sys.readdir root |> Array.to_list |> List.sort String.compare) in
    let issue path message = Issue {path; message} in
    let manifest_candidates = [ "lane.toml"; "lane.host.toml" ] in
    let manifest folder =
      let rec find_manifest = function
        | [] -> Ok None
        | filename :: rest ->
            let path = Filename.concat folder filename in
            (* lstat distinguishes an absent manifest from a dangling manifest link. *)
            match (try Ok (Some (Unix.lstat path)) with
              | Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
              | Unix.Unix_error (error, operation, _) ->
                  Error (operation ^ ": " ^ Unix.error_message error)) with
            | Ok None -> find_manifest rest
            | Error message -> Ok (Some (issue path message))
            | Ok (Some _) ->
                let* resolved = io (fun () -> Unix.realpath path) in
                if not (within ~base:root resolved) then
                  Ok (Some (issue path "Manifest points outside the packages folder"))
                else
                  let* stat = io (fun () -> Unix.stat resolved) in
                  if stat.Unix.st_kind <> Unix.S_REG then
                    Ok (Some (issue path "Manifest must be a regular file"))
                  else
                    match load_package ~path:resolved with
                    | Ok metadata ->
                        Ok (Some (Package {manifest_path=resolved; metadata; image=None}))
                    | Error message -> Ok (Some (issue path message)) in
      find_manifest manifest_candidates in
    (* Only non-hidden folders carrying a manifest can appear as a package or
       an issue. The catalog never walks the workspace. *)
    let found = List.filter_map (fun name ->
      if String.starts_with ~prefix:"." name then None
      else
        let path = Filename.concat root name in
        match io (fun () -> Unix.stat path) with
        | Error _ -> None
        | Ok stat when stat.Unix.st_kind <> Unix.S_DIR -> None
        | Ok _ -> (match manifest path with
          | Ok None -> None
          | Ok (Some entry) -> Some entry
          | Error message -> Some (issue path message))) names in
    (* Packages first, refused manifests grouped after them, so every surface
       shows installed packages as one list and rejections as another. *)
    let packages, refused = List.partition (function Package _ -> true | Issue _ -> false) found in
    Ok {root; entries = packages @ refused}

let to_json snapshot =
  let nullable = function None -> `Null | Some s -> `String s in
  (* A row nobody asked about carries no image field: a reader written before
     the question existed decodes the catalog unchanged. *)
  let image = function
    | None -> []
    | Some Image_available -> ["image", `Assoc ["state", `String "available"]]
    | Some (Image_unverified detail) ->
        ["image", `Assoc ["state", `String "unverified"; "detail", `String detail]] in
  let entry = function
    | Issue {path;message} -> `Assoc ["kind",`String "issue"; "path",`String path; "message",`String message]
    | Package {manifest_path;metadata;image=answer} -> `Assoc (([ "kind",`String "package";
        "manifest_path",`String manifest_path; "id",`String metadata.id; "title",`String metadata.title;
        "revision",`String metadata.revision; "description",nullable metadata.description]
        @ (match metadata.ui_category with None -> []
           | Some category -> ["ui_category", Lane_addon_category.to_json category])
        @ (match metadata.carried with None -> []
           | Some carried -> ["carried", `String (Lane_addon_carried.name carried)]))
        @ image answer) in
  `Assoc ["root",`String snapshot.root; "entries",`List (List.map entry snapshot.entries)]

(* Answers are positional, like the rows: one per package row in catalog order.
   An issue row takes none, so the caller pairs its answers with the package
   rows it asked about, not with every entry. *)
let record_images answers catalog =
  let is_package = function Package _ -> true | Issue _ -> false in
  if List.length answers <> List.length (List.filter is_package catalog.entries) then
    invalid_arg "Lane_addon_catalog.record_images: one answer per package row";
  let rec keep entries answers = match entries with
    | [] -> (match answers with
        | [] -> []
        | _ :: _ -> invalid_arg "Lane_addon_catalog.record_images: one answer per package row")
    | Package {manifest_path; metadata; image = _} :: rest_entries ->
        (match answers with
         | answer :: rest_answers ->
             Package {manifest_path; metadata; image = answer} :: keep rest_entries rest_answers
         | [] -> invalid_arg "Lane_addon_catalog.record_images: one answer per package row")
    | (Issue _ as issue) :: rest_entries -> issue :: keep rest_entries answers in
  { catalog with entries = keep catalog.entries answers }

let of_json json =
  let field name = function
    | `Assoc fields -> (match List.assoc_opt name fields with Some x -> Ok x | None -> Error ("missing " ^ name))
    | _ -> Error "expected catalog object" in
  let text name json = let* value = field name json in match value with
    | `String s when String.trim s <> "" -> Ok s | _ -> Error ("expected nonblank " ^ name) in
  let optional name json = let* value = field name json in match value with
    | `Null -> Ok None | `String s -> Ok (Some s) | _ -> Error ("expected string or null: " ^ name) in
  let image_of_json = function
    | `Assoc fields ->
        let state = match List.assoc_opt "state" fields with
          | Some (`String state) -> state | _ -> "" in
        (match state with
         | "available" -> Ok Image_available
         | "unverified" -> let* detail = text "detail" (`Assoc fields) in Ok (Image_unverified detail)
         | _ -> Error "unknown catalog image state")
    | _ -> Error "expected catalog image object" in
  (* [image] is optional so a catalog written before the engine was asked still
     decodes; present, it appears once and as an object. *)
  let image json = match json with
    | `Assoc fields -> (match List.filter (fun (name, _) -> name = "image") fields with
        | [] -> Ok None
        | [_, `Null] -> Ok None
        | [_, value] -> image_of_json value |> Result.map Option.some
        | _ -> Error "duplicate image")
    | _ -> Error "expected catalog object" in
  let entry json =
    let* kind = text "kind" json in
    match kind with
    | "issue" -> let* path = text "path" json in let* message = text "message" json in Ok (Issue {path;message})
    | "package" -> let* manifest_path = text "manifest_path" json in
        let* id = text "id" json in
        let* title = text "title" json in let* revision = text "revision" json in
        let* description = optional "description" json in
        let* ui_category = match json with
          | `Assoc fields -> (match List.filter (fun (name,_) -> name="ui_category") fields with
              | [] -> Ok None
              | [_,value] -> Lane_addon_category.of_json value |> Result.map Option.some
              | _::_::_ -> Error "duplicate ui_category")
          | _ -> Error "expected catalog object" in
        let* carried = match json with
          | `Assoc fields when List.mem_assoc "carried" fields ->
              let* name = text "carried" json in
              Option.to_result ~none:("unknown carried package: " ^ name) (Lane_addon_carried.of_name name)
              |> Result.map Option.some
          | _ -> Ok None in
        let* image = image json in
        Ok (Package {manifest_path;metadata={id;title;revision;description;ui_category;carried};image})
    | _ -> Error "unknown catalog entry kind" in
  let* root = text "root" json in
  let* raw = field "entries" json in
  let rec parse = function
    | [] -> Ok []
    | first::rest -> let* first = entry first in let* rest = parse rest in Ok (first::rest) in
  let* entries = match raw with `List xs -> parse xs | _ -> Error "expected catalog entries" in
  Ok {root;entries}
