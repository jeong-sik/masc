open Result.Syntax
module Exchange = Keeper_host_exchange

type t =
  | Storage_list
  | Host_list of Exchange.location
  | To_host of { folder : Exchange.location; path : string; name : string }
  | From_host of
      { folder : Exchange.location
      ; path : string
      ; name : string
      ; digest : Keeper_peer_artifact_ref.t option
      }
  | Export of { path : string }
  | Attach of { path : string; name : string }
  | Materialize of { path : string; artifact : Keeper_peer_artifact_ref.t }

let relative_path path =
  path <> ""
  && Filename.is_relative path
  && List.for_all
       (fun part -> part <> ".." && part <> "" && part <> ".")
       (String.split_on_char '/' path)
;;

let shared_folder fields =
  let* storage = match List.assoc_opt "storage" fields with
    | Some (`String name) when String.trim name <> "" -> Ok name
    | _ -> Error "storage must name a folder returned by storage_list"
  in
  let* directory = match List.assoc_opt "directory" fields with
    | None -> Ok []
    | Some (`String value) when List.for_all Exchange.valid_leaf (String.split_on_char '/' value) ->
        Ok (String.split_on_char '/' value)
    | _ -> Error "directory must be relative to the shared folder"
  in
  Ok (Exchange.Shared {storage; directory})
;;

let decode fields =
  let only keys =
    if List.for_all (fun (key, _) -> String.equal key "action" || List.mem key keys) fields
    then Ok ()
    else Error "Unexpected field for this artifact transfer action"
  in
  let path () =
    match List.assoc_opt "path" fields with
    | Some (`String value) when relative_path value -> Ok value
    | _ -> Error "path must be a nonempty relative sandbox path"
  in
  let name path =
    match List.assoc_opt "name" fields with
    | None when Exchange.valid_leaf (Filename.basename path) -> Ok (Filename.basename path)
    | Some (`String value) when Exchange.valid_leaf value -> Ok value
    | _ -> Error "name must be a single file name"
  in
  let transfer folder direction =
    let keys = match folder with
      | Exchange.Private -> ["path"; "name"]
      | Shared _ -> ["path"; "name"; "storage"; "directory"]
    in
    let* () = only (match direction with `Send -> keys | `Receive -> "sha256" :: keys) in
    let* path = path () in
    let* name = name path in
    match direction with
    | `Send -> Ok (To_host {folder; path; name})
    | `Receive ->
        let* digest = match List.assoc_opt "sha256" fields with
          | Some json -> Result.map Option.some (Keeper_peer_artifact_ref.of_json json)
          | None -> Ok None
        in
        Ok (From_host {folder; path; name; digest})
  in
  match List.assoc_opt "action" fields with
  | Some (`String "storage_list") ->
      let* () = only [] in Ok Storage_list
  | Some (`String "storage_files") ->
      let* () = only ["storage"; "directory"] in
      let* folder = shared_folder fields in Ok (Host_list folder)
  | Some (`String "from_storage") ->
      let* folder = shared_folder fields in transfer folder `Receive
  | Some (`String "to_storage") ->
      let* folder = shared_folder fields in transfer folder `Send
  | Some (`String "host_list") ->
      let* () = only [] in Ok (Host_list Private)
  | Some (`String "from_host") -> transfer Private `Receive
  | Some (`String "to_host") -> transfer Private `Send
  | Some (`String "export") ->
      let* () = only ["path"] in
      let* path = path () in Ok (Export {path})
  | Some (`String "attach") ->
      let* () = only ["path"; "name"] in
      let* path = path () in
      let* name = name path in
      Ok (Attach {path; name})
  | Some (`String "materialize") ->
      let* () = only ["path"; "artifact"] in
      let* path = path () in
      let* json = List.assoc_opt "artifact" fields |> Option.to_result ~none:"Materialize requires an artifact" in
      let* artifact = Keeper_peer_artifact_ref.of_json json in
      Ok (Materialize {path; artifact})
  | _ -> Error "unknown artifact transfer action"
;;

let of_json = function
  | `Assoc fields ->
      let keys = List.map fst fields in
      if List.length keys <> List.length (List.sort_uniq String.compare keys)
      then Error "Duplicate artifact transfer field"
      else decode fields
  | _ -> Error "Artifact request must be an object"
;;
