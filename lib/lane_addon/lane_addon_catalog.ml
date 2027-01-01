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

(* A declaration using [package] will run the server's verified folder.
   A copy with the same id cannot be declared by path either. Do not offer
   its title and ports as the preview of a different worker. *)
let selectable ~packages ~path metadata =
  match metadata.carried with
  | None -> Ok metadata
  | Some id ->
      let* observed =
        Lane_addon_carried.observe_manifest ~packages id
        |> Result.map_error (fun (r : Lane_addon_manifest.refusal) ->
             Lane_addon_manifest.error_to_string r.error)
      in
      if String.equal observed.manifest_path path then
        Ok (metadata_of_package observed.package)
      else
        Error (Printf.sprintf "This copy of %s is not the package installed with this server"
                 (Lane_addon_carried.name id))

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
                    match Result.bind (load_package ~path:resolved)
                            (selectable ~packages:root ~path:resolved) with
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

(* The TRPG preset and Music Studio each address their worker by the carried
   package name in both positions. A manifest's own fields never supply
   arguments to a proposed host command. *)
let carried_fields ~studio_arguments (id : Lane_addon_carried.id) =
  let name = Lane_addon_carried.name id in
  let registration arguments =
    [ "registration", `Assoc
        [ "run_id", `String name
        ; "arguments", `List (List.map (fun arg -> `String arg) arguments)
        ] ]
  in
  ("carried", `String name) ::
  (match id with
   | Trpg_table -> registration []
   | Music_studio -> registration (Lazy.force studio_arguments)
   | Candle_appraiser | Dos_machine_host | Msx_machine_host | Webhook | Camera
   | Operator_quiz | Signal_triggers | Vst_phrase | Design_studio | Theme_studio | Mac_apps | Madeof -> [])

let to_json ~studio_arguments snapshot =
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
           | Some carried -> carried_fields ~studio_arguments carried))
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
