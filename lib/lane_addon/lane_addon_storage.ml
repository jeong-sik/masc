open Result.Syntax
module Storage = Keeper_storage
module Exchange = Keeper_host_exchange

type location = { storage : string; directory : string list }
type operation =
  | List_folders
  | List_files of location
  | Read of location * string
  | Add of location * string * string
type request = { id : string; operation : operation }
let request_id r = r.id
let strings xs = `List (List.map (fun s -> `String s) xs)

let request_to_json {id; operation} =
  let at {storage; directory} =
    ["storage", `String storage; "directory", strings directory]
  in
  let kind, fields = match operation with
    | List_folders -> "storage_list", []
    | List_files loc -> "storage_files", at loc
    | Read (loc, name) -> "storage_read", ("name", `String name) :: at loc
    | Add (loc, name, bytes) ->
        "storage_add", ("name", `String name)
          :: ("content_base64", `String (Base64.encode_string bytes)) :: at loc
  in
  `Assoc (("kind", `String kind) :: ("request_id", `String id) :: fields)
;;

let parse fields =
  let keys = List.map fst fields in
  let text key = match List.assoc_opt key fields with
    | Some (`String s) when String.trim s <> "" -> Ok s
    | Some _ | None -> Error (key ^ " must be a non-blank string")
  in
  let only extra =
    let allowed = "kind" :: "request_id" :: extra in
    if List.length keys = List.length (List.sort_uniq String.compare keys)
       && List.for_all (fun key -> List.mem key allowed) keys
    then Ok () else Error "unexpected or duplicate storage request field"
  in
  let location extra =
    let* () = only ("storage" :: "directory" :: extra) in
    let* storage = text "storage" in
    let* () = Storage.validate_name storage |> Result.map_error Storage.error_message in
    let rec components acc = function
      | [] -> Ok (List.rev acc)
      | `String name :: rest when Exchange.valid_component name -> components (name :: acc) rest
      | _ :: _ -> Error "invalid storage directory component"
    in
    let* directory = match List.assoc_opt "directory" fields with
      | None -> Ok []
      | Some (`List names) -> components [] names
      | Some _ -> Error "directory must be an array of directory names"
    in
    Ok {storage; directory}
  in
  let filename () =
    let* name = text "name" in
    (* Reserved staging names are syntactically valid. Exchange responds
       invalid_name, so a worker can consume that refusal and move on. *)
    if Exchange.valid_component name then Ok name else Error "invalid storage file name"
  in
  let* id = text "request_id" in
  let* kind = text "kind" in
  let* operation = match kind with
    | "storage_list" -> let* () = only [] in Ok List_folders
    | "storage_files" -> let* loc = location [] in Ok (List_files loc)
    | "storage_read" ->
        let* loc = location ["name"] in
        let* name = filename () in
        Ok (Read (loc, name))
    | "storage_add" ->
        let* loc = location ["name"; "content_base64"] in
        let* name = filename () in
        (match List.assoc_opt "content_base64" fields with
         | Some (`String content) ->
             (match Base64.decode content with
              | Ok bytes when String.equal (Base64.encode_string bytes) content ->
                  Ok (Add (loc, name, bytes))
              | Ok _ | Error _ -> Error "content_base64 requires canonical padded base64")
         | Some _ | None -> Error "content_base64 requires a string")
    | _ -> Error "unknown storage request"
  in
  Ok {id; operation}
;;

let request_of_json = function
  | `Assoc fields -> parse fields
  | _ -> Error "storage request must be an object"
;;

let status name = `Assoc ["status", `String name]
let success fields = `Assoc (("status", `String "ok") :: fields)

let failure_code = function
  | Exchange.Storage_error Denied -> "not_allowed"
  | Storage_error (Invalid_name | Invalid_grants | Invalid_config | Registry_unavailable
                  | Change_unconfirmed | Registration_changed | Keeper_changed | Folder_unavailable)
  | Unavailable | Unsupported_file -> "unavailable"
  | Invalid_name -> "invalid_name"
  | Different_file -> "different_file"
  | Too_large -> "too_large"
  | Publication_incomplete -> "publication_incomplete"
  | Publication_uncertain -> "publication_uncertain"
;;

let failure err = status (failure_code err)

let record_audit ~base_path ~(lane : Storage.lane) ~loc ~direction ?name ?bytes ?sha256 ~outcome () =
  let config = Workspace.default_config base_path in
  if Sys.file_exists (Workspace.masc_dir config) then
    let fields =
      [ "storage", `String loc.storage
      ; "directory", `String (String.concat "/" loc.directory)
      ; "direction", `String direction
      ; "installation_id", `String lane.installation_id
      ]
      @ (match name with Some n -> [ "name", `String n ] | None -> [])
      @ (match bytes with Some b -> [ "bytes", `Int b ] | None -> [])
      @ (match sha256 with Some s -> [ "sha256", `String s ] | None -> [])
    in
    try
      Audit_log.log_action config ~agent_id:("lane:" ^ lane.installation_id)
        ~action:(Audit_log.Custom "shared_storage_transfer")
        ~details:(`Assoc fields) ~outcome ()
    with
    | Eio.Cancel.Cancelled _ as exn ->
        let bt = Printexc.get_raw_backtrace () in
        Printexc.raise_with_backtrace exn bt
    | exn ->
        Log.Misc.warn "lane shared storage audit write failed lane=%s storage=%s: %s"
          lane.installation_id loc.storage (Printexc.to_string exn)
;;

let perform ~base_path ~lane ~fits request =
  let max_bytes = Env_config_keeper.KeeperPeerArtifact.max_bytes () in
  let select {storage; directory} access =
    Exchange.select_lane ~base_path ~lane ~storage ~directory ~access
  in
  let run = function
    | List_folders ->
        let* folders = Storage.visible_to_lane ~base_path ~lane
          |> Result.map_error (fun reason -> Exchange.Storage_error reason) in
        let row (name, access) =
          `Assoc ["storage", `String name; "access", `String (Storage.access_name access)]
        in
        Ok (success ["folders", `List (List.map row folders)], None)
    | List_files loc ->
        let* folder = select loc Read in
        let* listing = Exchange.incoming folder ~max_bytes in
        let file (name, bytes) = `Assoc ["name", `String name; "bytes", `Int bytes] in
        Ok (success ["files", `List (List.map file listing.files);
                     "directories", strings listing.directories;
                     "unavailable", strings listing.unavailable], None)
    | Read (loc, name) ->
        let* folder = select loc Read in
        let* bytes = Exchange.receive folder ~name ~max_bytes in
        let sha = Agent_core_sha256.(to_hex (digest_string bytes)) in
        Ok (success (("content_base64", `String (Base64.encode_string bytes))
                     :: ["bytes", `Int (String.length bytes); "sha256", `String sha]),
            Some (loc, "from_storage", name, String.length bytes, sha))
    | Add (loc, name, content) ->
        let* folder = select loc Read_write in
        if String.length content > max_bytes then Error Exchange.Too_large else
        let sha = Agent_core_sha256.(to_hex (digest_string content)) in
        let response = success ["bytes", `Int (String.length content); "sha256", `String sha] in
        if not (fits response) then Error Exchange.Too_large else
        let* _ = Exchange.send folder ~name ~content in
        Ok (response, Some (loc, "to_storage", name, String.length content, sha))
  in
  match run request.operation with
  | Ok (json, audit_info) when fits json ->
      (match audit_info with
       | Some (loc, direction, name, bytes, sha256) ->
           record_audit ~base_path ~lane ~loc ~direction ~name ~bytes ~sha256
             ~outcome:Audit_log.Success ()
       | None -> ());
      json
  | Ok (_, audit_info) ->
      (match audit_info with
       | Some (loc, direction, name, bytes, sha256) ->
           record_audit ~base_path ~lane ~loc ~direction ~name ~bytes ~sha256
             ~outcome:(Audit_log.Failure "too_large") ()
       | None -> ());
      status "too_large"
  | Error error ->
      (match request.operation with
       | List_folders -> ()
       | List_files loc ->
           (match error with
            | Exchange.Storage_error Denied ->
                record_audit ~base_path ~lane ~loc ~direction:"storage_files"
                  ~outcome:(Audit_log.Failure "not_allowed") ()
            | Exchange.Storage_error (Invalid_name | Invalid_grants | Invalid_config
                                     | Registry_unavailable | Change_unconfirmed
                                     | Registration_changed | Keeper_changed | Folder_unavailable)
            | Invalid_name | Unavailable | Unsupported_file | Too_large | Different_file
            | Publication_incomplete | Publication_uncertain -> ())
       | Read (loc, name) ->
           record_audit ~base_path ~lane ~loc ~direction:"from_storage" ~name
             ~outcome:(Audit_log.Failure (failure_code error)) ()
       | Add (loc, name, _) ->
           record_audit ~base_path ~lane ~loc ~direction:"to_storage" ~name
             ~outcome:(Audit_log.Failure (failure_code error)) ());
      failure error
;;
